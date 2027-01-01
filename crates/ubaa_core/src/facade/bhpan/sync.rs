//! 同步小对象直接在内存中传输，签名授权只用于当次对象请求。
use super::{
    BhpanTransfer, ConnectionMode, EFAST, HttpMethod, Result, UbaaClient, UbaaError, object_upload,
    parse, wire,
};
use crate::auth::tree::SubsystemKind;
use crate::domain::bhpan::BhpanDupPolicy;
use crate::features::bhpan::object;
use serde_json::{Value, json};

/// 单个同步对象的内存传输上限。
pub const MAX_SYNC_MEMORY_BYTES: usize = 1024 * 1024;

impl UbaaClient {
    /// 创建或替换同步对象，返回最终登记的对象标识和新版本。
    /// 条件更新传入文件标识、空名称、失败策略和基版，其余上传传入父目录和名称。
    /// # Errors
    /// 参数错误、对象超限或传输失败时停止。基版冲突返回 `bhpan_version_conflict`，写入不重试。
    pub async fn bhpan_upload_bytes_sync(
        &self,
        parent_or_file_docid: &str,
        name: &str,
        bytes: &[u8],
        policy: BhpanDupPolicy,
        editedrev: Option<&str>,
    ) -> Result<(String, String)> {
        self.bhpan_upload_tracked(
            parent_or_file_docid,
            name,
            bytes,
            policy,
            editedrev,
            |_, _| Ok(()),
        )
        .await
    }

    pub(crate) async fn bhpan_upload_tracked(
        &self,
        parent_or_file_docid: &str,
        name: &str,
        bytes: &[u8],
        policy: BhpanDupPolicy,
        editedrev: Option<&str>,
        on_begin: impl FnOnce(&str, &str) -> Result<()>,
    ) -> Result<(String, String)> {
        if parent_or_file_docid.trim().is_empty() || bytes.len() > MAX_SYNC_MEMORY_BYTES {
            return Err(UbaaError::invalid_input("云盘目标为空或同步对象超过 1 MiB"));
        }
        if let Some(base) = editedrev {
            if base.trim().is_empty() || !name.is_empty() || policy != BhpanDupPolicy::Fail {
                return Err(UbaaError::invalid_input(
                    "条件更新需要有效基版、空名称和同名失败策略",
                ));
            }
        } else {
            super::write::name(name)?;
        }
        let _gate = self
            .auth_tree
            .subsystem_gate(SubsystemKind::Bhpan)
            .lock()
            .await;
        let (token, binding) = self.bhpan_ready_bound_unlocked(None).await?;
        let mut rt = self.runtime_for(ConnectionMode::Direct);
        let request = |operation: &str, body| {
            wire::request(
                &token,
                HttpMethod::Post,
                &format!("{EFAST}/file/{operation}"),
                Some(body),
                None,
            )
        };
        let check = |_: &crate::runtime::ClientRuntime| self.guard_bhpan_read_binding(&binding);
        let mut body = object_upload::upload_body(
            parent_or_file_docid,
            name,
            bytes.len() as u64,
            policy,
            editedrev,
        );
        body["client_mtime"] = json!(self.bhpan_client_mtime()?);
        rt.begin_non_idempotent_operation();
        let begin = wire::write_checked(&mut rt, request("osbeginupload", body)?, check).await;
        let begin = self.finish_bhpan_oauth_call(Some(&token), begin)?;
        let docid = parse::field(&begin, "docid")?;
        let rev = parse::field(&begin, "rev")?;
        if editedrev.is_some() && docid != parent_or_file_docid {
            return Err(parse::invalid());
        }
        let value: Value = parse::json(&begin)?;
        let mut put = object::authorization(&value["authrequest"], HttpMethod::Put)?;
        if put
            .headers
            .get("content-length")
            .is_some_and(|n| n.parse::<usize>().ok() != Some(bytes.len()))
        {
            return Err(parse::invalid());
        }
        on_begin(&docid, &rev)?;
        let original = put.clone();
        put.body = bytes.to_vec();
        let response = rt
            .object_upload(put, None, &BhpanTransfer::new(), || {
                self.guard_bhpan_read_binding(&binding)
            })
            .await
            .and_then(|response| object::success(&original, &response));
        response.map_err(|mut error| {
            error.retryable = false;
            error
        })?;
        let end = object_upload::end_body(&docid, &rev, editedrev);
        let result = wire::write_checked(&mut rt, request("osendupload", end)?, check).await;
        let receipt = self.finish_bhpan_oauth_call(Some(&token), result)?;
        object_upload::check_end(&receipt)?;
        self.guard_bhpan_read_binding(&binding)?;
        self.notify_bhpan_write();
        Ok((docid, rev))
    }

    /// 按指定版本下载同步对象。对授权大小和逐块接收的正文都执行上限检查。
    /// # Errors
    /// 超限、版本或长度不符时失败。尚未登记的对象返回 `bhpan_object_incomplete`。
    pub async fn bhpan_download_bytes_sync(
        &self,
        docid: &str,
        rev: &str,
        max_bytes: usize,
    ) -> Result<Vec<u8>> {
        if docid.trim().is_empty() || rev.trim().is_empty() || max_bytes > MAX_SYNC_MEMORY_BYTES {
            return Err(UbaaError::invalid_input(
                "请指定对象、版本及不超过 1 MiB 的下载上限",
            ));
        }
        let (auth, binding) = self
            .bhpan_call_bound_read(None, |mut rt, token, _| async move {
                wire::api(
                    &mut rt,
                    &token,
                    HttpMethod::Post,
                    &format!("{EFAST}/file/osdownload"),
                    Some(json!({"docid":docid,"rev":rev,"authtype":"QUERY_STRING"})),
                    None,
                    false,
                )
                .await
            })
            .await?;
        let value: Value = parse::json(&auth)?;
        let size = value["size"].as_u64().ok_or_else(parse::invalid)?;
        if size > max_bytes as u64 {
            return Err(UbaaError::invalid_input("同步对象超过下载上限"));
        }
        if value["rev"].as_str() != Some(rev) || value.get("docid").is_some_and(|id| id != docid) {
            return Err(parse::invalid());
        }
        let request = object::authorization(&value["authrequest"], HttpMethod::Get)?;
        self.guard_bhpan_read_binding(&binding)?;
        let response = self
            .runtime_for(ConnectionMode::Direct)
            .object_download_bytes(request.clone(), max_bytes)
            .await?;
        self.guard_bhpan_read_binding(&binding)?;
        object::success(&request, &response)?;
        if response.status != 200 || response.body.len() as u64 != size {
            return Err(parse::invalid());
        }
        Ok(response.body)
    }
}
