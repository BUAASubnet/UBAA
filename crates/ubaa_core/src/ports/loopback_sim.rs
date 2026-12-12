//! 仅供全栈体验测试（`ux-sim` feature）使用的本地回环 HTTP 仿真传输。
//!
//! 该模块不会随默认或发布构建编译；仅当配置目录下存在 `.ubaa_ux_sim_url` 且内容为
//! `http://127.0.0.1:<port>` 或 `http://[::1]:<port>` 时生效，绝不访问外部主机。

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use base64::Engine;
use base64::engine::general_purpose::STANDARD as BASE64;
use futures_util::stream;
use serde::{Deserialize, Serialize};
use url::{Host, Url};

use crate::connection::{GatewayProbe, NetworkState};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{
    HttpFileRange, HttpMethod, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport,
    StreamSink,
};

const SIM_URL_FILE: &str = ".ubaa_ux_sim_url";
const SIM_GATEWAY_FILE: &str = ".ubaa_ux_sim_gateway";

#[derive(Clone, Debug)]
pub(crate) struct LoopbackSimConfig {
    pub(crate) base_url: String,
    pub(crate) config_dir: PathBuf,
}

pub(crate) fn config_for(config_dir: &Path) -> Option<LoopbackSimConfig> {
    let raw = std::fs::read_to_string(config_dir.join(SIM_URL_FILE)).ok()?;
    let trimmed = raw.trim();
    valid_origin(trimmed).then(|| LoopbackSimConfig {
        base_url: trimmed.to_string(),
        config_dir: config_dir.to_path_buf(),
    })
}

pub(crate) fn valid_origin(trimmed: &str) -> bool {
    let Ok(parsed) = Url::parse(trimmed) else {
        return false;
    };
    if parsed.scheme() != "http"
        || parsed.port().unwrap_or(0) == 0
        || parsed.origin().ascii_serialization() != trimmed
    {
        return false;
    }
    matches!(
        parsed.host(),
        Some(Host::Ipv4(ip)) if ip == std::net::Ipv4Addr::LOCALHOST
    ) || matches!(
        parsed.host(),
        Some(Host::Ipv6(ip)) if ip.is_loopback()
    )
}

pub(crate) struct SimGatewayProbe {
    config_dir: PathBuf,
}

impl SimGatewayProbe {
    pub(crate) const fn new(config_dir: PathBuf) -> Self {
        Self { config_dir }
    }
}

impl GatewayProbe for SimGatewayProbe {
    fn probe(&self, _budget: Duration) -> NetworkState {
        let raw =
            std::fs::read_to_string(self.config_dir.join(SIM_GATEWAY_FILE)).unwrap_or_default();
        match raw.trim() {
            "off_campus" => NetworkState::OffCampus,
            "unknown" => NetworkState::Unknown,
            _ => NetworkState::Campus,
        }
    }
}

// 模拟服务不负责解密。只有本次任务中匹配的回环信封使用原参数，实际请求保持加密。
tokio::task_local! {
    static ENVELOPE_BODY: (String, Vec<u8>, Vec<u8>);
}

pub(crate) fn with_envelope_body<F: std::future::Future>(
    request: HttpRequest,
    payload: Vec<u8>,
    send: impl FnOnce(HttpRequest) -> F,
) -> impl std::future::Future<Output = F::Output> {
    ENVELOPE_BODY.scope(
        (request.url.clone(), request.body.clone(), payload),
        send(request),
    )
}

fn sim_body(request: &HttpRequest) -> String {
    ENVELOPE_BODY
        .try_with(|(url, body, value)| {
            (url == &request.url && body == &request.body).then(|| BASE64.encode(value))
        })
        .ok()
        .flatten()
        .unwrap_or_else(|| BASE64.encode(&request.body))
}

pub(crate) struct LoopbackSimTransport {
    endpoint: String,
    route: &'static str,
    client: reqwest::Client,
}

impl LoopbackSimTransport {
    pub(crate) fn new(base_url: &str, route: &'static str) -> Result<Self> {
        if !valid_origin(base_url) {
            return Err(UbaaError::invalid_input("模拟校园只允许本机回环地址"));
        }
        let client = reqwest::Client::builder()
            .retry(reqwest::retry::never())
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(30))
            .build()
            .map_err(|_| {
                UbaaError::new(
                    ErrorCode::InternalError,
                    ErrorKind::Internal,
                    false,
                    "无法构造回环仿真 HTTP 客户端",
                )
            })?;
        Ok(Self {
            endpoint: format!("{base_url}/__ubaa_sim/http"),
            route,
            client,
        })
    }

    async fn send_envelope(&self, kind: &str, request: HttpRequest) -> Result<HttpResponse> {
        let unwrapped_url = crate::connection::from_webvpn_url(&request.url)
            .ok()
            .filter(|unwrapped| unwrapped != &request.url);
        let body_base64 = sim_body(&request);
        let envelope = SimRequestEnvelope {
            route: self.route,
            kind,
            method: method_name(request.method),
            url: request.url,
            unwrapped_url,
            headers: request.headers,
            body_base64,
        };
        let encoded_req = serde_json::to_vec(&envelope).map_err(|_| {
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "无法编码回环仿真请求",
            )
        })?;
        let http_res = self
            .client
            .post(&self.endpoint)
            .header("Content-Type", "application/json")
            .body(encoded_req)
            .send()
            .await
            .map_err(|_| UbaaError::network_error("回环仿真服务不可达"))?;
        if !http_res.status().is_success() {
            return Err(UbaaError::network_error(format!(
                "回环仿真服务返回异常状态 {}",
                http_res.status().as_u16()
            )));
        }
        let raw_bytes = http_res
            .bytes()
            .await
            .map_err(|_| UbaaError::network_error("回环仿真响应读取失败"))?;
        let payload: SimResponseEnvelope = serde_json::from_slice(&raw_bytes)
            .map_err(|_| UbaaError::upstream_changed("回环仿真响应格式无效"))?;
        if let Some(err_kind) = payload.error_kind {
            let message = payload
                .error_message
                .unwrap_or_else(|| "仿真网络错误".to_string());
            return match err_kind.as_str() {
                "timeout" => Err(UbaaError::new(
                    ErrorCode::NetworkError,
                    ErrorKind::Network,
                    true,
                    message,
                )),
                "connect" | "network" => {
                    Err(UbaaError::network_error(message).with_zero_byte_connect_failure())
                }
                _ => Err(UbaaError::network_error(message)),
            };
        }
        let body = match payload.body_base64 {
            Some(encoded) => BASE64
                .decode(encoded)
                .map_err(|_| UbaaError::upstream_changed("回环仿真正文 base64 无效"))?,
            None => Vec::new(),
        };
        Ok(HttpResponse {
            status: payload.status.unwrap_or(200),
            final_url: payload.final_url.unwrap_or_default(),
            headers: payload.headers.unwrap_or_default(),
            body,
        })
    }
}

const fn method_name(method: HttpMethod) -> &'static str {
    match method {
        HttpMethod::Get => "GET",
        HttpMethod::Post => "POST",
        HttpMethod::Put => "PUT",
        HttpMethod::Delete => "DELETE",
    }
}

#[derive(Serialize)]
struct SimRequestEnvelope<'a> {
    route: &'a str,
    kind: &'a str,
    method: &'static str,
    url: String,
    unwrapped_url: Option<String>,
    headers: BTreeMap<String, String>,
    body_base64: String,
}

#[derive(Deserialize)]
struct SimResponseEnvelope {
    status: Option<u16>,
    final_url: Option<String>,
    headers: Option<BTreeMap<String, Vec<String>>>,
    body_base64: Option<String>,
    error_kind: Option<String>,
    error_message: Option<String>,
}

fn read_file_range(range: &mut HttpFileRange) -> Result<Vec<u8>> {
    range
        .file
        .seek(SeekFrom::Start(range.offset))
        .map_err(|_| UbaaError::invalid_input("无法定位仿真上传文件"))?;
    let mut slice = Vec::new();
    let mut limited = (&mut range.file).take(range.length);
    limited
        .read_to_end(&mut slice)
        .map_err(|_| UbaaError::invalid_input("无法读取仿真上传文件"))?;
    if let Some((prefix, suffix)) = &range.framing {
        let mut combined = Vec::with_capacity(prefix.len() + slice.len() + suffix.len());
        combined.extend_from_slice(prefix);
        combined.extend_from_slice(&slice);
        combined.extend_from_slice(suffix);
        return Ok(combined);
    }
    Ok(slice)
}

#[async_trait]
impl HttpTransport for LoopbackSimTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("execute", request).await
    }

    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("fast_connect", request).await
    }

    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("write", request).await
    }

    async fn download_stream(
        &self,
        request: HttpRequest,
        sink: &mut StreamSink,
    ) -> Result<HttpResponse> {
        let mut response = self.send_envelope("download_stream", request).await?;
        let body = std::mem::take(&mut response.body);
        let chunks = stream::once(async move { Ok(body) });
        sink.receive(response, chunks).await
    }

    async fn upload(
        &self,
        mut request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        observer.check()?;
        if let Some(mut range) = body {
            let bytes = read_file_range(&mut range)?;
            observer.set_total(bytes.len() as u64);
            observer.advance(bytes.len() as u64);
            request.body = bytes;
        }
        self.send_envelope("upload", request).await
    }

    async fn download(
        &self,
        request: HttpRequest,
        mut destination: File,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        observer.check()?;
        let mut response = self.send_envelope("download", request).await?;
        let bytes = std::mem::take(&mut response.body);
        observer.set_total(bytes.len() as u64);
        destination
            .write_all(&bytes)
            .map_err(|_| UbaaError::invalid_input("无法写入仿真下载文件"))?;
        destination
            .flush()
            .map_err(|_| UbaaError::invalid_input("无法刷盘仿真下载文件"))?;
        observer.advance(bytes.len() as u64);
        Ok(response)
    }
}

// PPT 导出不经过学校传输。客户端只能向启动器提供的回环服务读取清单和离线图片。
pub(crate) async fn slide_urls(client: &reqwest::Client, urls: &[Url]) -> Result<Vec<Url>> {
    let server = std::env::var("UBAA_SIM_CAMPUS").unwrap_or_default();
    if !valid_origin(&server) {
        return Err(UbaaError::invalid_input("缺少本机媒体服务地址"));
    }
    let response = client
        .get(format!("{server}/__ubaa_sim/media-manifest"))
        .send()
        .await
        .map_err(|_| UbaaError::network_error("无法读取模拟课件清单"))?;
    if !response.status().is_success() {
        return Err(UbaaError::network_error("模拟课件清单缺失"));
    }
    let bytes = response
        .bytes()
        .await
        .map_err(|_| UbaaError::network_error("模拟课件清单不完整"))?;
    let manifest =
        serde_json::from_slice(&bytes).map_err(|_| UbaaError::invalid_input("模拟课件清单无效"))?;
    urls.iter()
        .map(|url| slide_url(&server, &manifest, url))
        .collect()
}

fn slide_url(server: &str, manifest: &BTreeMap<String, String>, url: &Url) -> Result<Url> {
    let name = manifest.get(url.as_str()).map(String::as_str);
    match name {
        Some(name @ ("0.jpg" | "12000.jpg")) if valid_origin(server) => {
            Url::parse(&format!("{server}/__ubaa_sim/media/{name}"))
                .map_err(|_| UbaaError::invalid_input("模拟课件地址无效"))
        }
        _ => Err(UbaaError::invalid_input("缺少对应的模拟课件")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn 模拟博雅只替换本次回环信封不修改加密请求() {
        let request = HttpRequest::post("https://example.invalid/sscv/fixture", b"cipher".to_vec());
        let other = HttpRequest::post("https://example.invalid/other", b"cipher".to_vec());
        let value = serde_json::json!({"course":"fixture"});
        with_envelope_body(
            request.clone(),
            value.to_string().into_bytes(),
            |request| async move {
                assert_eq!(sim_body(&request), BASE64.encode(value.to_string()));
                assert_eq!(sim_body(&other), BASE64.encode(b"cipher"));
                assert_eq!(request.body, b"cipher");
            },
        )
        .await;
        assert_eq!(sim_body(&request), BASE64.encode(b"cipher"));
    }
}

#[cfg(test)]
#[test]
fn 模拟校园只下载清单内的课件() {
    let url = Url::parse("https://example.invalid/0.jpg").unwrap();
    let server = "http://127.0.0.1:4242";
    let manifest = std::collections::BTreeMap::from([(url.to_string(), "0.jpg".to_owned())]);
    let mapped = slide_url(server, &manifest, &url).unwrap();
    assert_eq!(
        mapped.as_str(),
        "http://127.0.0.1:4242/__ubaa_sim/media/0.jpg"
    );
    assert!(slide_url("https://example.invalid", &manifest, &url).is_err());
    assert!(slide_url(server, &manifest, &url.join("other").unwrap()).is_err());
}
