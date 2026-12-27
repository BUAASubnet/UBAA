use super::{CHUNK, Source, chunk_count, chunk_len, encode, file::unreadable};
use crate::{
    domain::{
        ConnectionMode,
        bhpan::{BhpanTransferPhase as Phase, transfer::BhpanTransfer},
    },
    error::{ErrorCode, Result, UbaaError},
    features::multipart::Multipart,
    features::spoc::{SpocCredential, auth::with_spoc_auth_retry, files::file_response},
    ports::{HttpRequest, HttpResponse},
    runtime::ClientRuntime,
};
use serde_json::Value;
use std::path::Path;
use tokio::fs::File;

const UPLOAD: &str = "https://spoc.buaa.edu.cn/inco-filesystem/fileManagerSystem/uploadFile";
const MERGE: &str = "https://spoc.buaa.edu.cn/inco-filesystem/fileManagerSystem/mergeFile";

fn fields(source: &Source, number: u64) -> [(&'static str, String); 8] {
    [
        ("chunkNumber", number.to_string()),
        ("chunkSize", CHUNK.to_string()),
        (
            "currentChunkSize",
            chunk_len(source.size, number).to_string(),
        ),
        ("totalSize", source.size.to_string()),
        ("identifier", source.md5.clone()),
        ("filename", source.name.clone()),
        ("relativePath", source.name.clone()),
        ("totalChunks", chunk_count(source.size).to_string()),
    ]
}

async fn send(runtime: &mut ClientRuntime, request: HttpRequest, write: bool) -> Result<Value> {
    let endpoint = request.url.clone();
    let response = if runtime.mode() == ConnectionMode::Direct {
        runtime.request_bearer_only(request, write).await
    } else if write {
        runtime.request_non_idempotent(request).await
    } else {
        runtime.request(request).await
    }
    .map_err(|error| upload_error(error, write))?;
    response_json(runtime, &endpoint, &response)
}
fn upload_error(error: UbaaError, write: bool) -> UbaaError {
    if write && error.code == ErrorCode::OutcomeUnknown {
        UbaaError::upstream_changed("文件上传未完成，请重新准备以探测已上传分片")
    } else {
        error
    }
}
fn response_json(
    runtime: &ClientRuntime,
    endpoint: &str,
    response: &HttpResponse,
) -> Result<Value> {
    file_response(runtime, response).map_err(UbaaError::with_business_authentication)?;
    if response.status != 200 || response.final_url != endpoint {
        return Err(invalid());
    }
    serde_json::from_slice(&response.body).map_err(|_| invalid())
}

pub(super) async fn upload(
    runtime: &mut ClientRuntime,
    source: &Source,
    file: &mut File,
    progress: &BhpanTransfer,
) -> Result<(String, SpocCredential)> {
    let mut probe = url::Url::parse(&runtime.url(UPLOAD)?).map_err(|_| invalid())?;
    probe.query_pairs_mut().extend_pairs(fields(source, 1));
    progress.set(Phase::Uploading, 0, source.size);
    let (reply, credential) = with_spoc_auth_retry(runtime, move |runtime, credential| {
        let request =
            HttpRequest::get(probe.as_str()).with_header("Token", credential.token_header());
        Box::pin(async move { Ok((send(runtime, request, false).await?, credential.clone())) })
    })
    .await?;
    let stamp = runtime.business_rejection_stamp();
    match reply["mc"].as_bool() {
        Some(true) => return Ok((file_id(&reply["data"])?, credential)),
        Some(false) => {}
        None => return Err(invalid()),
    }
    let existing = match reply.get("data") {
        Some(Value::Null) => vec![],
        Some(Value::Array(values)) => values
            .iter()
            .map(|item| item.as_u64().ok_or_else(invalid))
            .collect::<Result<Vec<_>>>()?,
        _ => return Err(invalid()),
    };
    for number in 1..=chunk_count(source.size) {
        progress.ensure_active()?;
        source.check_metadata(file).await?;
        let length = chunk_len(source.size, number);
        if existing.contains(&number) {
            progress.advance(length);
            continue;
        }
        let url = runtime.url(UPLOAD)?;
        let (request, range) = Multipart {
            before: &fields(source, number),
            name: "file",
            filename: &source.name,
            mime: mime(&source.name),
            after: &[],
        }
        .file_part(url.clone(), file, (number - 1) * CHUNK, length)
        .await
        .map_err(|_| unreadable())?;
        let request = request.with_header("Token", credential.token_header());
        progress.ensure_active()?;
        let response = runtime
            .upload_file_part(request, range, progress)
            .await
            .map_err(|error| upload_error(error, true))?;
        let response = response_json(runtime, &url, &response).inspect_err(|error| {
            reject_credential(runtime, stamp, &credential, error);
        })?;
        if response.get("mc").and_then(Value::as_bool) != Some(false)
            || response.get("data") != Some(&Value::Null)
        {
            return Err(invalid());
        }
    }
    source.check_metadata(file).await?;
    progress.ensure_active()?;
    progress.set(Phase::Finalizing, source.size, source.size);
    let body = encode(&[
        ("identifier", &source.md5),
        ("filename", &source.name),
        ("totalSize", &source.size.to_string()),
    ]);
    let request = HttpRequest::post(runtime.url(MERGE)?, body.into_bytes())
        .with_header(
            "Content-Type",
            "application/x-www-form-urlencoded; charset=UTF-8",
        )
        .with_header("Token", credential.token_header());
    let reply = send(runtime, request, true).await.inspect_err(|error| {
        reject_credential(runtime, stamp, &credential, error);
    })?;
    Ok((file_id(&reply)?, credential))
}

fn reject_credential(
    runtime: &mut ClientRuntime,
    stamp: Option<crate::session::business_cache::BusinessCacheStamp>,
    credential: &SpocCredential,
    error: &UbaaError,
) {
    use crate::session::business_cache::{BusinessMaterial, BusinessScope};
    if error.is_business_authentication() {
        runtime.reject_business_material(
            stamp,
            BusinessScope::Spoc,
            BusinessMaterial::Spoc(credential.clone()),
        );
        runtime
            .feature_state()
            .spoc
            .clear_credential_if_matches(credential);
    }
}

fn invalid() -> UbaaError {
    UbaaError::upstream_changed("SPOC 文件服务未返回可确认的结果")
}
fn file_id(value: &Value) -> Result<String> {
    value["id"]
        .as_str()
        .filter(|id| !id.trim().is_empty())
        .map(str::to_owned)
        .ok_or_else(invalid)
}

fn mime(name: &str) -> &'static str {
    let ext = Path::new(name)
        .extension()
        .and_then(|ext| ext.to_str())
        .unwrap_or_default()
        .to_ascii_lowercase();
    match ext.as_str() {
        "rar" => "application/vnd.rar",
        "pdf" | "zip" | "docx" | "pptx" | "doc" | "ppt" | "txt" | "jpg" | "jpeg" | "png" => {
            mime_guess::from_ext(&ext)
                .first_raw()
                .expect("已登记的作业格式")
        }
        _ => "application/octet-stream",
    }
}

#[test]
fn 作业分片保留压缩包类型和未知类型回退() {
    assert_eq!(mime("文件.RAR"), "application/vnd.rar");
    assert_eq!(mime("文件.zip"), "application/zip");
    assert_eq!(mime("文件.xlsx"), "application/octet-stream");
}
