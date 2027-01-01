use super::{Authority, UbaaClient, parse, share, wire};
use crate::domain::{
    ConnectionMode, SecretValue,
    bhpan::{
        BhpanDupPolicy, BhpanItemKind, BhpanPreparedWrite, BhpanScope, BhpanShareSettings,
        BhpanTransferPhase, BhpanWriteIntent, BhpanWriteReceipt,
    },
};
use crate::error::{Result, UbaaError};
use crate::ports::HttpMethod;
use serde_json::{Value, json};

pub(super) struct Mutation {
    method: HttpMethod,
    path: String,
    body: Option<Value>,
    secondary: Option<SecretValue>,
    receipt: Receipt,
    created_at: std::time::Instant,
    upload: Option<PendingUpload>,
    object_upload: Option<Box<super::object_upload::PendingObjectUpload>>,
}
enum Receipt {
    Empty,
    Item(Authority),
    Share(parse::Share),
    UpdateShare(parse::Share),
    FastUpload,
}
struct PendingUpload {
    source: crate::features::bhpan::upload::FileSnapshot,
    transfer: super::BhpanTransfer,
}
impl Drop for PendingUpload {
    fn drop(&mut self) {
        self.transfer.cancel();
    }
}
impl Mutation {
    fn new(
        method: HttpMethod,
        path: String,
        body: Option<Value>,
        secondary: Option<SecretValue>,
        receipt: Receipt,
    ) -> Self {
        Self {
            method,
            path,
            body,
            secondary,
            receipt,
            created_at: std::time::Instant::now(),
            upload: None,
            object_upload: None,
        }
    }

    pub(super) fn take_object_upload(
        mut self,
    ) -> Option<(
        Box<super::object_upload::PendingObjectUpload>,
        std::time::Instant,
    )> {
        self.object_upload
            .take()
            .map(|upload| (upload, self.created_at))
    }
    pub(super) fn object_upload(upload: super::object_upload::PendingObjectUpload) -> Self {
        Self {
            method: HttpMethod::Post,
            path: String::new(),
            body: None,
            secondary: None,
            receipt: Receipt::Empty,
            created_at: std::time::Instant::now(),
            upload: None,
            object_upload: Some(Box::new(upload)),
        }
    }

    pub(super) fn fast_upload(
        body: Value,
        source: crate::features::bhpan::upload::FileSnapshot,
        transfer: super::BhpanTransfer,
    ) -> Self {
        Self {
            method: HttpMethod::Post,
            path: format!("{}/file/dupload", wire::EFAST),
            body: Some(body),
            secondary: None,
            receipt: Receipt::FastUpload,
            created_at: std::time::Instant::now(),
            upload: Some(PendingUpload { source, transfer }),
            object_upload: None,
        }
    }
}

pub(super) fn name(name: &str) -> Result<()> {
    if name.trim().is_empty()
        || name.contains(['/', '\\', '\0', '\r', '\n'])
        || matches!(name, "." | "..")
    {
        Err(UbaaError::invalid_input("名称不能为空，也不能含路径分隔符"))
    } else {
        Ok(())
    }
}
pub(super) fn settings(s: &BhpanShareSettings) -> Result<()> {
    if s.title.trim().is_empty()
        || s.limited_times < BhpanShareSettings::UNLIMITED_TIMES
        || s.limited_times == 0
        || s.permissions.is_empty()
    {
        return Err(UbaaError::invalid_input("分享标题、访问次数或权限无效"));
    }
    chrono::DateTime::parse_from_rfc3339(&s.expires_at)
        .map_err(|_| UbaaError::invalid_input("分享有效期格式无效"))?;
    Ok(())
}

fn share_body(item: &parse::ShareItem, settings: &BhpanShareSettings, password: &str) -> Value {
    json!({"item":{"id":item.id,"type":item.kind,"allow":settings.permissions},"title":settings.title,
        "expires_at":settings.expires_at,"password":password,"limited_times":settings.limited_times})
}
fn share_from(item: parse::ShareItem, s: BhpanShareSettings, password: &str) -> parse::Share {
    parse::Share {
        path: None,
        accessed_times: None,
        created_at: None,
        id: String::new(),
        title: s.title,
        expires_at: s.expires_at,
        password: crate::domain::SecretValue::new(password),
        limited_times: s.limited_times,
        item: parse::ShareItem {
            allow: s.permissions,
            ..item
        },
    }
}

fn item_label(a: &Authority) -> &str {
    if a.scope == BhpanScope::Personal && a.item.id == a.root_id {
        "个人云盘"
    } else {
        &a.item.name
    }
}

fn summary(state: &super::state::BhpanState, intent: &BhpanWriteIntent) -> Result<String> {
    let result = match &intent {
        BhpanWriteIntent::CreateFolder { parent, name } => {
            format!("在「{}」中新建「{name}」", item_label(&state.item(parent)?))
        }
        BhpanWriteIntent::Rename { item, name } => {
            format!("将「{}」重命名为「{name}」", item_label(&state.item(item)?))
        }
        BhpanWriteIntent::Move { item, destination }
        | BhpanWriteIntent::Copy { item, destination } => format!(
            "「{}」→「{}」",
            item_label(&state.item(item)?),
            item_label(&state.item(destination)?)
        ),
        BhpanWriteIntent::Recycle { item }
        | BhpanWriteIntent::Restore { item }
        | BhpanWriteIntent::RestoreWithPolicy { item, .. }
        | BhpanWriteIntent::RestoreRevision { item, .. }
        | BhpanWriteIntent::DeleteForever { item }
        | BhpanWriteIntent::CreateShare { item, .. } => item_label(&state.item(item)?).to_owned(),
        BhpanWriteIntent::UpdateShare { share, .. } | BhpanWriteIntent::CancelShare { share } => {
            state.share(share)?.0.title
        }
    };
    Ok(result)
}
fn recycle_target(state: &super::state::BhpanState, item: &str) -> Result<Authority> {
    let a = state.item(item)?;
    if a.scope != BhpanScope::Recycle {
        return Err(UbaaError::invalid_input("请选择回收站条目"));
    }
    Ok(a)
}
fn files(
    state: &super::state::BhpanState,
    intent: BhpanWriteIntent,
) -> Result<(Mutation, &'static str)> {
    let copy = matches!(&intent, BhpanWriteIntent::Copy { .. });
    let intent = match intent {
        BhpanWriteIntent::Restore { item } => BhpanWriteIntent::RestoreWithPolicy {
            item,
            policy: BhpanDupPolicy::Fail,
        },
        other => other,
    };
    let (path, body, receipt, description) = match intent {
        BhpanWriteIntent::CreateFolder { parent, name: n } => {
            name(&n)?;
            let mut a = state.item(&parent)?;
            a.personal()?;
            a.folder()?;
            let body = json!({"docid":a.item.id,"name":n,"ondup":1});
            a.item.name = n;
            a.item.created = None;
            a.item.modified = None;
            (
                format!("{}/dir/create", wire::EFAST),
                Some(body),
                Receipt::Item(a),
                "新建文件夹",
            )
        }
        BhpanWriteIntent::Rename { item, name: n } => {
            name(&n)?;
            let a = state.item(&item)?;
            a.personal()?;
            (
                format!("{}/dir/rename", wire::EFAST),
                Some(json!({"docid":a.item.id,"name":n,"ondup":1})),
                Receipt::Empty,
                "重命名",
            )
        }
        BhpanWriteIntent::Move { item, destination }
        | BhpanWriteIntent::Copy { item, destination } => {
            return relocate(state, &item, &destination, copy);
        }
        BhpanWriteIntent::Recycle { item } => {
            let a = state.item(&item)?;
            a.personal()?;
            (
                match a.item.kind {
                    BhpanItemKind::Folder => format!("{}/dir/delete", wire::EFAST),
                    BhpanItemKind::File => format!("{}/file/delete", wire::EFAST),
                },
                Some(json!({"docid":a.item.id})),
                Receipt::Empty,
                "移入回收站",
            )
        }
        BhpanWriteIntent::RestoreRevision { item, rev } => {
            let a = state.item(&item)?;
            a.personal()?;
            if a.item.kind != BhpanItemKind::File || rev.trim().is_empty() {
                return Err(UbaaError::invalid_input("请选择文件和需要恢复的版本"));
            }
            (
                format!("{}/file/restorerevision", wire::EFAST),
                Some(json!({"docid":a.item.id,"rev":rev})),
                Receipt::Empty,
                "恢复文件历史版本",
            )
        }
        BhpanWriteIntent::RestoreWithPolicy { item, policy } => {
            let mut a = recycle_target(state, &item)?;
            let description = match policy {
                BhpanDupPolicy::Overwrite => {
                    return Err(UbaaError::invalid_input("回收站恢复不支持覆盖同名文件"));
                }
                BhpanDupPolicy::Fail => "恢复回收站条目",
                BhpanDupPolicy::Rename => "恢复回收站条目，重名时自动改名",
            };
            a.scope = BhpanScope::Personal;
            (
                format!("{}/recycle/restore", wire::EFAST),
                Some(json!({"docid":a.item.id,"ondup":policy as u8})),
                Receipt::Item(a),
                description,
            )
        }
        BhpanWriteIntent::DeleteForever { item } => {
            let a = recycle_target(state, &item)?;
            (
                format!("{}/recycle/delete", wire::EFAST),
                Some(json!({"docid":a.item.id})),
                Receipt::Empty,
                "永久删除，无法恢复",
            )
        }
        _ => return Err(UbaaError::invalid_input("请选择文件管理操作")),
    };
    Ok((
        Mutation::new(HttpMethod::Post, path, body, None, receipt),
        description,
    ))
}
fn relocate(
    state: &super::state::BhpanState,
    item: &str,
    destination: &str,
    copy: bool,
) -> Result<(Mutation, &'static str)> {
    let mut secondary = None;
    let (path, body, receipt, description) = {
        let a = state.item(item)?;
        let dest = state.item(destination)?;
        dest.personal()?;
        dest.folder()?;
        if copy {
            if a.scope == BhpanScope::Recycle {
                return Err(UbaaError::invalid_input("请先恢复回收站条目"));
            }
            secondary.clone_from(&a.token);
        } else {
            a.personal()?;
        }
        let path = if copy { "copy" } else { "move" };
        let body = json!({"docid":a.item.id,"destparent":dest.item.id,"ondup":1});
        let a = Authority {
            token: None,
            scope: BhpanScope::Personal,
            root_kind: dest.root_kind,
            root_id: dest.root_id,
            context: String::new(),
            ..a
        };
        (
            format!("{}/dir/{path}", wire::EFAST),
            Some(body),
            Receipt::Item(a),
            if copy {
                "复制或另存到个人网盘"
            } else {
                "移动"
            },
        )
    };
    Ok((
        Mutation::new(HttpMethod::Post, path, body, secondary, receipt),
        description,
    ))
}
fn shares(
    state: &super::state::BhpanState,
    intent: BhpanWriteIntent,
) -> Result<(Mutation, &'static str)> {
    let mut method = HttpMethod::Post;
    let (path, body, receipt, description) = match intent {
        BhpanWriteIntent::CreateShare { item, settings: s } => {
            settings(&s)?;
            let a = state.item(&item)?;
            a.personal()?;
            let item = parse::ShareItem {
                id: Some(a.item.id),
                kind: Some(
                    if a.item.kind == BhpanItemKind::Folder {
                        "folder"
                    } else {
                        "file"
                    }
                    .into(),
                ),
                allow: s.permissions.clone(),
            };
            let password = s.password.expose_secret().to_owned();
            (
                format!("{}/document/anonymous", wire::LINKS),
                Some(share_body(&item, &s, &password)),
                Receipt::Share(share_from(item, s, &password)),
                "创建分享",
            )
        }
        BhpanWriteIntent::UpdateShare {
            share: h,
            settings: s,
        } => {
            settings(&s)?;
            let (old, can_update) = state.share(&h)?;
            if !can_update {
                return Err(UbaaError::invalid_input(
                    "该分享记录缺少完整目标关联，请从分享历史管理更新",
                ));
            }
            let old_password = old.password.clone();
            let password = if s.keep_password {
                old_password.expose_secret().to_owned()
            } else {
                s.password.expose_secret().to_owned()
            };
            let body = share_body(&old.item, &s, &password);
            let mut updated = share_from(old.item, s, &password);
            updated.id = old.id;
            updated.created_at = old.created_at;
            updated.path = old.path;
            updated.accessed_times = old.accessed_times;
            method = HttpMethod::Put;
            (
                format!(
                    "{}/document/anonymous/{}",
                    wire::LINKS,
                    share::id(&updated.id)?
                ),
                Some(body),
                Receipt::UpdateShare(updated),
                "更新分享",
            )
        }
        BhpanWriteIntent::CancelShare { share: h } => {
            let (s, _) = state.share(&h)?;
            method = HttpMethod::Delete;
            (
                format!("{}/document/anonymous/{}", wire::LINKS, share::id(&s.id)?),
                None,
                Receipt::Empty,
                "取消分享链接",
            )
        }
        _ => return Err(UbaaError::invalid_input("请选择分享管理操作")),
    };
    Ok((
        Mutation::new(method, path, body, None, receipt),
        description,
    ))
}
impl UbaaClient {
    /// 直接通过 `CommandExecutor` 执行一次云盘文件或分享写入（`&self`，无 `WriteIntent` / `OutcomeUnknown`）。
    ///
    /// # Errors
    /// 会话未就绪、参数无效、网络失败或上游拒绝写入时返回错误。
    pub async fn bhpan_execute_write(&self, intent: BhpanWriteIntent) -> Result<BhpanWriteReceipt> {
        self.execute_command_write_with_client(
            crate::facade::command_executor::WriteCommandSpec {
                target: crate::routing::domains::RouteTarget::Bhpan,
                subsystem: Some(crate::auth::tree::SubsystemKind::Bhpan),
                impacts: Vec::new(),
                extra_queries: Vec::new(),
                singleflight_domains: &["bhpan"],
                resource_name: "bhpan",
            },
            move |client, rt| {
                let intent = intent.clone();
                Box::pin(async move {
                    let token = client.bhpan_ready_unlocked().await?;
                    let m = {
                        let bhpan = client.lock_bhpan();
                        if matches!(
                            &intent,
                            BhpanWriteIntent::CreateShare { .. }
                                | BhpanWriteIntent::UpdateShare { .. }
                                | BhpanWriteIntent::CancelShare { .. }
                        ) {
                            shares(&bhpan, intent)?.0
                        } else {
                            files(&bhpan, intent)?.0
                        }
                    };
                    let request =
                        wire::request(&token, m.method, &m.path, m.body, m.secondary.as_ref())?;
                    rt.begin_non_idempotent_operation();
                    let result = wire::write_checked(rt, request, |_| Ok(())).await;
                    let bytes = client.finish_bhpan_oauth_call(Some(&token), result)?;
                    client.parse_write_receipt(m.receipt, &bytes)
                })
            },
        )
        .await
        .map(|routed| routed.data)
        .map_err(|routed_err| routed_err.error)
    }

    /// 准备一次文件或分享操作，只返回绑定当前目标的确认句柄（兼容 `AgendaSyncService` `before_commit`）。
    /// # Errors
    /// 句柄、对象作用域或协议输入无效时不发出业务写入。
    pub async fn bhpan_prepare_write(
        &self,
        intent: BhpanWriteIntent,
    ) -> Result<BhpanPreparedWrite> {
        self.bhpan_ready().await?;
        let mut bhpan = self.lock_bhpan();
        let target = summary(&bhpan, &intent)?;
        let (mutation, description) = if matches!(
            &intent,
            BhpanWriteIntent::CreateShare { .. }
                | BhpanWriteIntent::UpdateShare { .. }
                | BhpanWriteIntent::CancelShare { .. }
        ) {
            shares(&bhpan, intent)?
        } else {
            files(&bhpan, intent)?
        };
        let handle = uuid::Uuid::new_v4().to_string();
        bhpan.pending.insert(handle.clone(), mutation);
        Ok(BhpanPreparedWrite {
            handle,
            description: format!("{description}：{target}"),
            route: ConnectionMode::Direct,
        })
    }

    /// 消费一次性确认，最终业务请求至多发送一次（`&self`，`reqwest::retry::never()`）。
    /// # Errors
    /// 发送前或发送后错误保持真实网络/超时/业务错误，不再转为 `OutcomeUnknown`。
    pub async fn bhpan_commit_write(&self, handle: &str) -> Result<BhpanWriteReceipt> {
        self.bhpan_scope()?;
        let (mut m, binding) = {
            let mut bhpan = self.lock_bhpan();
            let binding = bhpan
                .binding
                .clone()
                .ok_or_else(super::bhpan_session_changed)?;
            let mutation = bhpan
                .pending
                .remove(handle)
                .ok_or_else(|| UbaaError::invalid_input("云盘确认已消费或失效，请重新选择目标"))?;
            (mutation, binding)
        };
        if m.created_at.elapsed() > std::time::Duration::from_mins(5) {
            return Err(UbaaError::invalid_input(
                "云盘确认已过期，请刷新目标后重新确认",
            ));
        }
        if let Some(upload) = m.object_upload.take() {
            return self.commit_object_upload(upload).await;
        }
        let _gate = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Bhpan)
            .lock()
            .await;
        self.bhpan_scope()?;
        let (token, _) = self.bhpan_ready_bound_unlocked(Some(&binding)).await?;
        let request = wire::request(&token, m.method, &m.path, m.body, m.secondary.as_ref())?;
        let mut rt = self.runtime_for(ConnectionMode::Direct);
        rt.begin_non_idempotent_operation();
        let result = wire::write_checked(&mut rt, request, |_| {
            self.check_bhpan_binding(&binding)?;
            if let Some(upload) = &m.upload {
                upload.source.verify()?;
                upload.transfer.ensure_active()?;
                let p = upload.transfer.progress();
                upload
                    .transfer
                    .set(BhpanTransferPhase::Submitting, p.bytes, p.total);
            }
            Ok(())
        })
        .await;
        let bytes = match self.finish_bhpan_oauth_call(Some(&token), result) {
            Ok(bytes) => bytes,
            Err(error) => {
                if let Some(upload) = &m.upload {
                    let p = upload.transfer.progress();
                    upload.transfer.set(
                        if p.phase == BhpanTransferPhase::Cancelled {
                            BhpanTransferPhase::Cancelled
                        } else {
                            BhpanTransferPhase::Failed
                        },
                        p.bytes,
                        p.total,
                    );
                }
                return Err(error);
            }
        };
        let result = self.parse_write_receipt(m.receipt, &bytes);
        if let Some(upload) = &m.upload {
            let p = upload.transfer.progress();
            upload.transfer.set(
                match &result {
                    Ok(_) => BhpanTransferPhase::Completed,
                    Err(_) => BhpanTransferPhase::Failed,
                },
                p.bytes,
                p.total,
            );
        }
        if result.is_ok() {
            self.notify_bhpan_write();
        }
        result
    }

    pub(super) fn notify_bhpan_write(&self) {
        if let Ok(mutation_seq) =
            self.repository
                .invalidate(ConnectionMode::Direct, &[], &[], &["bhpan"])
        {
            self.events.emit(crate::events::CoreEvent::ResourceUpdated {
                scope_key: None,
                resource: "bhpan".to_owned(),
                mutation_seq,
                batch_final: true,
            });
        }
    }

    fn parse_write_receipt(&self, receipt: Receipt, bytes: &[u8]) -> Result<BhpanWriteReceipt> {
        let mut result = BhpanWriteReceipt {
            item: None,
            share: None,
        };
        match receipt {
            Receipt::Empty => {}
            Receipt::FastUpload => {
                let value: Value = parse::json(bytes).map_err(|_| wire::unknown())?;
                match value.get("success").and_then(Value::as_bool) {
                    Some(true) => {}
                    Some(false) => {
                        return Err(UbaaError::new(
                            crate::error::ErrorCode::UpstreamUnavailable,
                            crate::error::ErrorKind::Upstream,
                            false,
                            "秒传未成功，请先刷新目标后再决定",
                        ));
                    }
                    None => return Err(wire::unknown()),
                }
            }
            Receipt::Item(mut a) => {
                a.item.rev = None;
                a.item.id = parse::field(bytes, "docid").map_err(|_| wire::unknown())?;
                result.item = Some(self.lock_bhpan().publish(a));
            }
            Receipt::Share(mut s) => {
                s.id = parse::field(bytes, "id").map_err(|_| wire::unknown())?;
                share::id(&s.id).map_err(|_| wire::unknown())?;
                result.share = Some(self.lock_bhpan().publish_share(s, true));
            }
            Receipt::UpdateShare(s) => {
                result.share = Some(self.lock_bhpan().publish_share(s, true));
            }
        }
        Ok(result)
    }
}

#[cfg(test)]
mod share_boundaries {
    use super::*;

    #[test]
    fn 分享次数接受不限或正值且保留不过期时间() {
        for (times, ok) in [(-2, false), (-1, true), (0, false), (1, true)] {
            let settings = BhpanShareSettings {
                title: "合成分享".into(),
                expires_at: "1970-01-01T08:00:00+08:00".into(),
                password: crate::domain::SecretValue::new(""),
                keep_password: false,
                limited_times: times,
                permissions: vec![crate::domain::bhpan::BhpanPermission::Display],
            };
            assert_eq!(super::settings(&settings).is_ok(), ok);
        }
    }
}
