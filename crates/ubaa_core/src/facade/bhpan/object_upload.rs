use super::{BhpanTransfer, BhpanUploadSource, UbaaClient, parse, state::Authority, wire};
use crate::{
    domain::{
        ConnectionMode, SecretValue,
        bhpan::{BhpanDupPolicy, BhpanPreparedWrite, BhpanTransferPhase, BhpanWriteReceipt},
    },
    error::{Result, UbaaError},
    features::bhpan::{multipart, object, upload::FileSnapshot},
    ports::{HttpMethod, HttpRequest},
};
use serde_json::{Value, json};

pub(super) fn upload_body(
    docid: &str,
    name: &str,
    length: u64,
    policy: BhpanDupPolicy,
    editedrev: Option<&str>,
) -> Value {
    let mut body = json!({"docid":docid,"length":length,"name":if editedrev.is_some(){""}else{name},"ondup":policy as u8});
    if let Some(base) = editedrev {
        body["editedrev"] = json!(base);
    }
    body
}
pub(super) fn end_body(docid: &str, rev: &str, editedrev: Option<&str>) -> Value {
    let mut body = json!({"docid":docid,"rev":rev});
    if let Some(base) = editedrev {
        body["editedrev"] = json!(base);
    }
    body
}
pub(super) fn check_end(bytes: &[u8]) -> Result<Option<String>> {
    let value: Value = parse::json(bytes).map_err(|_| wire::unknown())?;
    if !value.is_object() || value.get("error").is_some() {
        return Err(wire::unknown());
    }
    Ok(value
        .get("name")
        .and_then(Value::as_str)
        .filter(|name| !name.is_empty())
        .map(str::to_owned))
}

pub(super) struct PendingObjectUpload {
    pub(super) source: FileSnapshot,
    binding: super::state::Binding,
    parent: Authority,
    name: String,
    policy: BhpanDupPolicy,
    base: Option<crate::domain::bhpan::BhpanFileVersion>,
    uploaded: Option<(String, String)>,
    initial_rejection: bool,
    pub(super) transfer: BhpanTransfer,
}
impl Drop for PendingObjectUpload {
    fn drop(&mut self) {
        self.transfer.cancel();
    }
}
impl UbaaClient {
    /// 选择本机文件并执行上传（个人文档库优先尝试秒传，未命中回退普通或分片上传）。
    /// # Errors
    /// 文件、目录授权、账号、取消或路线变化时拒绝。
    pub async fn bhpan_upload_file(
        &self,
        parent: &str,
        source: impl Into<BhpanUploadSource>,
        name: &str,
        transfer: BhpanTransfer,
    ) -> Result<BhpanWriteReceipt> {
        self.bhpan_upload_file_with_policy(parent, source, name, transfer, BhpanDupPolicy::Fail)
            .await
    }

    /// 按指定同名策略上传文件，改名或覆盖直接使用对象上传协议。
    /// # Errors
    /// 目标无效、文件变化或传输失败时返回错误。
    pub async fn bhpan_upload_file_with_policy(
        &self,
        parent: &str,
        source: impl Into<BhpanUploadSource>,
        name: &str,
        transfer: BhpanTransfer,
        policy: BhpanDupPolicy,
    ) -> Result<BhpanWriteReceipt> {
        let source = source.into();
        source.verify_current()?;
        let can_fast = self.lock_bhpan().item(parent).is_ok_and(|item| {
            matches!(
                item.root_kind,
                crate::domain::bhpan::BhpanRootKind::Personal
                    | crate::domain::bhpan::BhpanRootKind::All
            ) && item.scope != crate::domain::bhpan::BhpanScope::Recycle
        });
        if can_fast && policy == BhpanDupPolicy::Fail {
            let fast_res = self
                .bhpan_prepare_fast_upload(parent, source.clone(), name, transfer.clone())
                .await;
            match fast_res {
                Ok(prepared) => return self.bhpan_commit_write(&prepared.handle).await,
                Err(error)
                    if (matches!(
                        error.code,
                        crate::error::ErrorCode::PermissionDenied
                            | crate::error::ErrorCode::ParseError
                    ) || error.message == "秒传只支持个人文档库")
                        && error.kind != crate::error::ErrorKind::Authentication
                        && transfer.ensure_active().is_ok() =>
                {
                    // 云端无相同文件、非个人文档库或上游不支持预检时，重置进度并回退至普通/分片上传；
                    // 本地文件变更或不可读（InvalidInput）必须立即终止，绝不回退或发起传输。
                    transfer.reset_for_fallback();
                }
                Err(error) => return Err(error),
            }
        }
        let prepared = self
            .bhpan_prepare_upload_with_policy(parent, source, name, transfer, policy)
            .await?;
        self.bhpan_commit_write(&prepared.handle).await
    }

    /// 准备一次普通或分片云盘上传。
    ///
    /// # Errors
    /// 目录无权上传、文件无效或预处理失败时返回错误。
    pub async fn bhpan_prepare_upload(
        &self,
        parent: &str,
        source: impl Into<BhpanUploadSource>,
        name: &str,
        transfer: BhpanTransfer,
    ) -> Result<BhpanPreparedWrite> {
        self.bhpan_prepare_upload_with_policy(parent, source, name, transfer, BhpanDupPolicy::Fail)
            .await
    }

    /// 准备一次指定同名策略的普通或分片上传。
    /// # Errors
    /// 目标无效、文件变化或预处理失败时返回错误。
    pub async fn bhpan_prepare_upload_with_policy(
        &self,
        parent: &str,
        source: impl Into<BhpanUploadSource>,
        name: &str,
        transfer: BhpanTransfer,
        policy: BhpanDupPolicy,
    ) -> Result<BhpanPreparedWrite> {
        transfer.claim()?;
        self.bhpan_scope()?;
        super::write::name(name)?;
        let parent = self.lock_bhpan().item(parent)?;
        parent.folder()?;
        if parent.scope == crate::domain::bhpan::BhpanScope::Recycle {
            return Err(UbaaError::invalid_input("回收站不能上传文件"));
        }
        self.prepare_object_upload(parent, source.into(), name, transfer, policy, None)
            .await
    }
    pub(super) async fn prepare_object_upload(
        &self,
        parent: Authority,
        selection: BhpanUploadSource,
        name: &str,
        transfer: BhpanTransfer,
        policy: BhpanDupPolicy,
        base: Option<crate::domain::bhpan::BhpanFileVersion>,
    ) -> Result<BhpanPreparedWrite> {
        let binding = self.bhpan_binding();
        let control = transfer.clone();
        let source = tokio::task::spawn_blocking(move || FileSnapshot::select(selection, &control))
            .await
            .map_err(|_| UbaaError::invalid_input("本机文件读取任务未完成"))??;
        self.bhpan_scope()?;
        transfer.ensure_active()?;
        let handle = uuid::Uuid::new_v4().to_string();
        transfer.set(BhpanTransferPhase::AwaitingConfirmation, 0, source.length);
        let suffix = match policy {
            BhpanDupPolicy::Fail => "",
            BhpanDupPolicy::Rename => "，重名时自动改名",
            BhpanDupPolicy::Overwrite => "，覆盖同名文件",
        };
        let description = format!("上传 {} 到 {}{suffix}", name, parent.item.name);
        let upload = PendingObjectUpload {
            source,
            binding: binding.clone(),
            parent,
            name: name.into(),
            transfer,
            base,
            policy,
            uploaded: None,
            initial_rejection: false,
        };
        let mut bhpan = self.lock_bhpan();
        if bhpan.binding.as_ref() != Some(&binding) {
            return Err(UbaaError::invalid_input("上传所属账号或路线已变化"));
        }
        bhpan.pending.insert(
            handle.clone(),
            super::write::Mutation::object_upload(upload),
        );
        Ok(BhpanPreparedWrite {
            handle,
            description,
            route: ConnectionMode::Direct,
        })
    }
    pub(super) async fn commit_object_upload(
        &self,
        upload: Box<PendingObjectUpload>,
    ) -> Result<BhpanWriteReceipt> {
        let (result, _) = self.commit_object_upload_result(upload).await;
        result.map(|()| BhpanWriteReceipt {
            item: None,
            share: None,
        })
    }
    pub(super) async fn commit_object_upload_result(
        &self,
        mut upload: Box<PendingObjectUpload>,
    ) -> (Result<()>, Option<crate::domain::bhpan::BhpanFileVersion>) {
        let prepared = (|| {
            upload.source.verify()?;
            upload.transfer.ensure_active()
        })();
        if let Err(error) = prepared {
            return (Err(error), None);
        }
        let _gate = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Bhpan)
            .lock()
            .await;
        let scope = self
            .bhpan_scope()
            .and_then(|()| self.guard_bhpan_read_binding(&upload.binding));
        if let Err(error) = scope {
            return (Err(error), None);
        }
        let token = match &upload.parent.token {
            Some(token) => Ok(token.clone()),
            None => self
                .bhpan_ready_bound_unlocked(Some(&upload.binding))
                .await
                .map(|(token, _)| token),
        };
        let token = match token {
            Ok(token) => token,
            Err(error) => return (Err(error), None),
        };
        let result = Box::pin(self.run_object_upload(&mut upload, &token)).await;
        let oauth = upload.parent.token.is_none().then_some(&token);
        let result = self.finish_bhpan_oauth_call(oauth, result);
        let version = upload.uploaded.as_ref().map(|(docid, rev)| {
            let mut authority = upload.parent.clone();
            authority.item.id.clone_from(docid);
            authority.item.kind = crate::domain::bhpan::BhpanItemKind::File;
            authority.item.name.clone_from(&upload.name);
            self.publish_bhpan_version(
                authority,
                rev.clone(),
                i64::try_from(upload.source.length).unwrap_or(i64::MAX),
                upload.name.clone(),
            )
        });
        let phase = if result.is_ok() {
            BhpanTransferPhase::Completed
        } else if upload.transfer.progress().phase == BhpanTransferPhase::Cancelled {
            BhpanTransferPhase::Cancelled
        } else {
            BhpanTransferPhase::Failed
        };
        let progress = upload.transfer.progress();
        upload
            .transfer
            .set(phase, progress.bytes, upload.source.length);
        if result.is_ok() {
            self.notify_bhpan_write();
        }
        (result, version)
    }
    async fn run_object_upload(
        &self,
        upload: &mut PendingObjectUpload,
        token: &SecretValue,
    ) -> Result<()> {
        let length = upload.source.length;
        upload
            .transfer
            .set(BhpanTransferPhase::Submitting, 0, length);
        let body = upload_body(
            &upload.parent.item.id,
            &upload.name,
            length,
            upload.policy,
            upload.base.as_ref().map(|base| base.rev.as_str()),
        );
        let (docid, rev) = self.upload_objects(upload, token, body).await?;
        upload.source.verify()?;
        upload.transfer.ensure_active()?;
        upload
            .transfer
            .set(BhpanTransferPhase::Finalizing, length, length);
        let end = end_body(
            &docid,
            &rev,
            upload.base.as_ref().map(|base| base.rev.as_str()),
        );
        let bytes = self.upload_api("osendupload", end, token, upload).await?;
        if let Some(name) = check_end(&bytes)? {
            upload.name = name;
        }
        upload.source.verify()?;
        Ok(())
    }
    async fn upload_objects(
        &self,
        upload: &mut PendingObjectUpload,
        token: &SecretValue,
        body: Value,
    ) -> Result<(String, String)> {
        let length = upload.source.length;
        let result = if length <= multipart::SMALL_MAX {
            let mut body = body;
            body["client_mtime"] = json!(self.bhpan_client_mtime()?);
            let bytes = self
                .upload_api("osbeginupload", body, token, upload)
                .await?;
            let value: Value = parse::json(&bytes)?;
            let docid = parse::field(&bytes, "docid")?;
            let rev = parse::field(&bytes, "rev")?;
            if upload.base.as_ref().is_some_and(|base| base.docid != docid) {
                return Err(parse::invalid());
            }
            upload.uploaded = Some((docid.clone(), rev.clone()));
            let request = object::authorization(
                value.get("authrequest").ok_or_else(parse::invalid)?,
                HttpMethod::Put,
            )?;
            upload
                .transfer
                .set(BhpanTransferPhase::Uploading, 0, length);
            self.upload_range(upload, request, 0, length).await?;
            (docid, rev)
        } else {
            let bytes = self
                .upload_api("osinitmultiupload", body, token, upload)
                .await?;
            let docid = parse::field(&bytes, "docid")?;
            let rev = parse::field(&bytes, "rev")?;
            if upload.base.as_ref().is_some_and(|base| base.docid != docid) {
                return Err(parse::invalid());
            }
            upload.uploaded = Some((docid.clone(), rev.clone()));
            let uploadid = parse::field(&bytes, "uploadid")?;
            let count = length.div_ceil(multipart::PART_SIZE);
            let bytes=self.upload_api("osuploadpart",json!({"docid":docid,"rev":rev,"uploadid":uploadid,"parts":format!("1-{count}")}),token,upload).await?;
            let requests = multipart::parts(&bytes, count)?;
            upload
                .transfer
                .set(BhpanTransferPhase::Uploading, 0, length);
            let mut partinfo = serde_json::Map::new();
            let mut offset = 0u64;
            for (index, request) in requests.into_iter().enumerate() {
                let size = (length - offset).min(multipart::PART_SIZE);
                let response = self.upload_range(upload, request, offset, size).await?;
                let etag = response
                    .header_first("etag")
                    .map(str::trim)
                    .map(|value| value.trim_matches('"'))
                    .filter(|value| !value.is_empty() && !value.contains(['\r', '\n']))
                    .ok_or_else(parse::invalid)?;
                partinfo.insert((index + 1).to_string(), json!([etag, size]));
                offset += size;
            }
            if offset != length {
                return Err(parse::invalid());
            }
            upload
                .transfer
                .set(BhpanTransferPhase::Finalizing, length, length);
            let bytes = self
                .upload_api(
                    "oscompleteupload",
                    json!({"docid":docid,"rev":rev,"uploadid":uploadid,"partinfo":partinfo}),
                    token,
                    upload,
                )
                .await?;
            let (mut request, xml) = object::completion(&bytes)?;
            request.body = xml;
            let original = request.clone();
            let response = self
                .runtime_for(ConnectionMode::Direct)
                .object_upload(request, None, &upload.transfer, || upload.source.verify())
                .await?;
            object::success(&original, &response).map_err(|mut err| {
                err.retryable = false;
                err
            })?;
            (docid, rev)
        };
        Ok(result)
    }
    async fn upload_api(
        &self,
        operation: &str,
        body: Value,
        token: &SecretValue,
        upload: &mut PendingObjectUpload,
    ) -> Result<Vec<u8>> {
        upload.source.verify()?;
        upload.transfer.ensure_active()?;
        let request = wire::request(
            token,
            HttpMethod::Post,
            &format!("{}/file/{operation}", wire::EFAST),
            Some(body),
            None,
        )?;
        let url = request.url.clone();
        let mut rt = self.runtime_for(ConnectionMode::Direct);
        rt.begin_non_idempotent_operation();
        let response = tokio::select! {
            biased;
            error=upload.transfer.cancelled()=>return Err(error),
            result=rt.request_bearer_only_checked(request, true, |_| {
                self.check_bhpan_binding(&upload.binding)?;
                upload.source.verify()?;
                upload.transfer.ensure_active()
            })=>result?,
        };
        if matches!(operation, "osbeginupload" | "osinitmultiupload")
            && response.final_url == url
            && matches!(response.status, 400 | 401 | 403 | 404 | 409)
        {
            upload.initial_rejection = true;
        }
        wire::finish(&url, response, true)
    }

    async fn upload_range(
        &self,
        upload: &PendingObjectUpload,
        request: HttpRequest,
        offset: u64,
        length: u64,
    ) -> Result<crate::ports::HttpResponse> {
        if request
            .headers
            .get("content-length")
            .is_some_and(|value| value.parse::<u64>().ok() != Some(length))
        {
            return Err(parse::invalid());
        }
        let body = upload.source.range(offset, length)?;
        let original = request.clone();
        let response = self
            .runtime_for(ConnectionMode::Direct)
            .object_upload(request, Some(body), &upload.transfer, || {
                self.check_bhpan_binding(&upload.binding)?;
                upload.source.verify()
            })
            .await?;
        object::success(&original, &response).map_err(|mut err| {
            err.retryable = false;
            err
        })?;
        upload.source.verify()?;
        Ok(response)
    }
}
