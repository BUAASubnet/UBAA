//! 邮箱账号、短连接与缓存的统一入口。目标操作需要携带生成引用时的绑定代次。
use super::{AccountFence, UbaaClient};
use crate::cache::{CacheInvalidation, CachePayload, CacheQuery, CacheWriteMode, ReadFence};
use crate::domain::{
    ConnectionMode,
    mail::{
        MailBindingStatus, MailComposeRequest, MailDetail, MailDraftSaved, MailFolder,
        MailInboxSnapshot, MailQuery, MailReplyTemplate, MailSendOutcome, MailSendStatus,
        MailTarget, MailTrashOutcome,
    },
};
use crate::error::{Result, UbaaError};
use crate::features::mail::{
    MAX_BYTES, MailCredential,
    imap::Imap,
    parse::{Stored, matching_sender, validate_address},
    smtp,
    tls::connect_mail_tls,
};
use std::{
    collections::VecDeque,
    path::Path,
    sync::{Arc, MutexGuard},
};
use tokio::net::TcpStream;
use tokio_rustls::client::TlsStream;
use zeroize::Zeroizing;

#[derive(Default)]
pub(super) struct MailState {
    credential: Option<MailCredential>,
    pub(super) mail_binding_epoch: u64,
    pub(super) bodies: VecDeque<Arc<Stored>>,
}

impl MailState {
    pub(super) fn reset(&mut self) {
        self.mail_binding_epoch += 1;
        self.credential = None;
        self.bodies.clear();
    }

    fn status(&self) -> MailBindingStatus {
        MailBindingStatus {
            bound: self.credential.is_some(),
            aliases: self
                .credential
                .as_ref()
                .map_or_else(Vec::new, |c| c.aliases.clone()),
            email: self.credential.as_ref().map(|c| c.email.clone()),
            binding_epoch: self.mail_binding_epoch.cast_signed(),
        }
    }

    fn cached(&mut self, t: &MailTarget) -> Option<Arc<Stored>> {
        let pos = self
            .bodies
            .iter()
            .position(|m| m.detail.envelope.target == *t)?;
        let entry = self.bodies.remove(pos)?;
        self.bodies.push_front(entry.clone());
        Some(entry)
    }

    fn insert(&mut self, m: Arc<Stored>) {
        self.bodies
            .retain(|old| old.detail.envelope.target != m.detail.envelope.target);
        self.bodies.push_front(m);
        self.bodies.truncate(20);
    }
}

pub(crate) struct MailAccess<'a> {
    client: &'a UbaaClient,
    fence: AccountFence,
    epoch: u64,
    pub(crate) credential: MailCredential,
}

impl MailAccess<'_> {
    fn current(&self) -> Result<MutexGuard<'_, MailState>> {
        let state = self.client.mail_state();
        self.fence.check()?;
        if self.epoch != state.mail_binding_epoch
            || !self
                .client
                .account_fence()
                .is_some_and(|f| f.same_scope(&self.fence))
        {
            return Err(UbaaError::shared_account_conflict());
        }
        Ok(state)
    }

    pub(crate) fn check_current(&self) -> Result<()> {
        self.current().map(drop)
    }

    pub(crate) async fn cancelled(&self) -> UbaaError {
        tokio::select! {
            ()=self.client.consumer_closed.cancelled()=>UbaaError::client_closed(),
            ()=self.fence.revoked()=>UbaaError::shared_account_conflict(),
        }
    }

    pub(crate) async fn gate(&self) -> Result<()> {
        self.check_current()?;
        self.client
            .runtime_for(ConnectionMode::Direct)
            .check_school_requests_async()
            .await?;
        self.check_current()?;
        Ok(())
    }

    pub(crate) async fn imap(&self) -> Result<Imap<'_, TlsStream<TcpStream>>> {
        Imap::login(connect_mail_tls("imap.buaa.edu.cn", 993), self).await
    }

    pub(crate) fn auth_failed(&self) -> UbaaError {
        if let Ok(mut state) = self.current()
            && state
                .credential
                .as_ref()
                .is_some_and(|c| Arc::ptr_eq(&c.password, &self.credential.password))
        {
            if self.client.reset_binding(&mut state).is_err() {
                tracing::warn!("邮箱认证失效后无法保存绑定代次");
            }
            if self.client.invalidate_mail(None, false).is_err() {
                tracing::warn!("邮箱认证失效后无法清理缓存");
            }
        }
        UbaaError::business_rejected("邮箱认证失败，请重新绑定客户端专用密码")
            .with_diagnostic("mail", "mail_authentication_failed")
    }

    pub(crate) fn invalidate(&self, folder: Option<&str>, metrics: bool) {
        if let Ok(mut state) = self.current() {
            state
                .bodies
                .retain(|m| folder.is_some_and(|f| m.detail.envelope.target.folder != f));
            if self.client.invalidate_mail(folder, metrics).is_err() {
                tracing::warn!("邮箱缓存失效操作失败");
            }
        }
    }

    fn publish(
        &self,
        fence: Option<&ReadFence>,
        query: CacheQuery,
        payload: CachePayload,
    ) -> Result<()> {
        let _state = self.current()?;
        let _ = self.client.persist_read_cache(
            fence,
            ConnectionMode::Direct,
            query,
            payload,
            CacheWriteMode::ReplaceComplete,
        );
        Ok(())
    }

    async fn load(&self, t: &MailTarget, limit: u32) -> Result<Arc<Stored>> {
        if let Some(entry) = self.current()?.cached(t) {
            return Ok(entry);
        }
        let entry = Arc::new(self.imap().await?.detail(t, limit).await?);
        let mut state = self.current()?;
        if !entry.detail.truncated_due_to_size {
            state.insert(entry.clone());
        }
        Ok(entry)
    }

    async fn flag(&self, t: &MailTarget, flag: &str, value: bool) -> Result<()> {
        let result = self.imap().await?.flag(t, flag, value).await;
        if let Ok(mut state) = self.current() {
            let seen = flag == "\\Seen";
            // 标记不改变 MIME 内容，详情页随后下载附件时仍可命中内存。
            state.bodies.retain_mut(|entry| {
                if entry.detail.envelope.target != *t {
                    return true;
                }
                let Some(stored) = Arc::get_mut(entry) else {
                    return false;
                };
                if result.is_err() {
                    return false;
                }
                if seen {
                    stored.detail.envelope.seen = value;
                } else {
                    stored.detail.envelope.flagged = value;
                }
                true
            });
            if self.client.invalidate_mail(Some(&t.folder), seen).is_err() {
                tracing::warn!("标记邮件后无法清理缓存");
            }
        }
        result
    }

    pub(crate) async fn prepare_send(&self, r: &MailComposeRequest) -> Result<smtp::Prepared> {
        let sender = resolve_sender(&self.credential, r.from.as_deref())?;
        let reply = if let Some(t) = &r.reply_to_target {
            Some(self.imap().await?.reply(t, r.reply_all).await?)
        } else {
            None
        };
        smtp::compose(&sender, r, reply.as_ref(), false).await
    }
}

fn resolve_sender(credential: &MailCredential, from: Option<&str>) -> Result<String> {
    let primary = &credential.email;
    matching_sender(
        primary,
        &credential.aliases,
        from.filter(|s| !s.is_empty()).unwrap_or(primary),
    )
    .map(str::to_owned)
    .ok_or_else(|| UbaaError::invalid_input("发件邮箱不在已验证地址列表中"))
}

impl MailBindingStatus {
    /// 返回已验证发件地址的标准写法。
    #[must_use]
    pub fn sender(&self, address: &str) -> Option<&str> {
        matching_sender(self.email.as_deref()?, &self.aliases, address)
    }
}

fn normalize_alias(mut alias: String) -> Result<String> {
    validate_address(&alias)?;
    alias.make_ascii_lowercase();
    if !alias.ends_with("@buaa.edu.cn") {
        return Err(UbaaError::invalid_input("请填写北航邮箱地址"));
    }
    Ok(alias)
}

fn credential(
    email: String,
    password: Zeroizing<String>,
    aliases: Vec<String>,
) -> Result<MailCredential> {
    validate_address(&email)?;
    if !email.to_ascii_lowercase().ends_with("@buaa.edu.cn")
        || password.is_empty()
        || password.contains(['\n', '\r', '\0'])
    {
        return Err(UbaaError::invalid_input("请填写北航邮箱与客户端专用密码"));
    }
    let mut verified = Vec::new();
    for alias in aliases {
        let alias = normalize_alias(alias)?;
        if !email.eq_ignore_ascii_case(&alias) && !verified.contains(&alias) {
            verified.push(alias);
        }
    }
    Ok(MailCredential {
        email,
        password: Arc::new(password),
        aliases: verified,
    })
}

impl UbaaClient {
    pub(super) fn mail_state(&self) -> MutexGuard<'_, MailState> {
        self.mail
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    fn mail_fence(&self) -> Result<AccountFence> {
        let fence = self
            .account_fence()
            .ok_or_else(UbaaError::shared_account_conflict)?;
        fence.check()?;
        Ok(fence)
    }

    pub(crate) fn mail_access(&self, epoch: i64) -> Result<MailAccess<'_>> {
        let state = self.mail_state();
        if state.mail_binding_epoch.cast_signed() != epoch {
            return Err(UbaaError::business_rejected("邮箱绑定已变化，请刷新"));
        }
        Ok(MailAccess {
            client: self,
            fence: self.mail_fence()?,
            epoch: state.mail_binding_epoch,
            credential: state
                .credential
                .clone()
                .ok_or_else(|| UbaaError::business_rejected("请先绑定校园邮箱"))?,
        })
    }

    fn invalidate_mail(&self, folder: Option<&str>, metrics: bool) -> Result<()> {
        let queries: &[CacheQuery] = if metrics {
            &[CacheQuery::CampusMetrics]
        } else {
            &[]
        };
        self.repository
            .invalidate(
                ConnectionMode::Direct,
                &[CacheInvalidation::Mail {
                    folder: folder.map(str::to_owned),
                }],
                queries,
                &[],
            )
            .map(|_| ())
            .map_err(|e| UbaaError::cache_busy().with_cache_error(e))
    }

    fn reset_binding(&self, state: &mut MailState) -> Result<()> {
        state.reset();
        let next = self
            .repository
            .with_sqlite_slot(|slot| {
                slot.map(|repo| repo.user.advance_mail_binding_epoch())
                    .transpose()
            })
            .map_err(|e| UbaaError::cache_busy().with_cache_error(e))?;
        if let Some(next) = next {
            state.mail_binding_epoch = next;
        }
        Ok(())
    }
    fn replace_mail(
        &self,
        state: &mut MailState,
        next: Option<MailCredential>,
    ) -> Result<MailBindingStatus> {
        self.reset_binding(state)?;
        self.invalidate_mail(None, false)?;
        state.credential = next;
        Ok(state.status())
    }

    /// 恢复宿主安全存储中的专用密码。
    /// # Errors
    /// 账号、凭据格式或缓存失效操作异常时返回错误。
    pub fn set_mail_credential(
        &self,
        email: String,
        password: Zeroizing<String>,
        aliases: Vec<String>,
    ) -> Result<MailBindingStatus> {
        let mut state = self.mail_state();
        self.mail_fence()?;
        let next = credential(email, password, aliases)?;
        if state.credential.as_ref().is_some_and(|old| {
            !old.email.eq_ignore_ascii_case(&next.email) || old.password != next.password
        }) {
            return self.replace_mail(&mut state, Some(next));
        }
        if let Some(epoch) = self
            .repository
            .with_sqlite_slot(|slot| slot.map(|repo| repo.user.mail_binding_epoch()).transpose())
            .map_err(|e| UbaaError::cache_busy().with_cache_error(e))?
        {
            state.mail_binding_epoch = epoch;
        }
        if let Some(old) = state.credential.as_mut() {
            old.aliases = next.aliases;
        } else {
            state.credential = Some(next);
        }
        Ok(state.status())
    }

    /// 用当前专用密码验证别名，保留绑定代次和邮箱快照。
    /// # Errors
    /// 绑定已变化、地址无效或登录失败时返回错误。
    pub async fn verify_and_add_mail_alias(
        &self,
        epoch: i64,
        alias: String,
    ) -> Result<MailBindingStatus> {
        self.verify_mail_alias(epoch, alias, connect_mail_tls("imap.buaa.edu.cn", 993))
            .await
    }

    async fn verify_mail_alias<T: tokio::io::AsyncRead + tokio::io::AsyncWrite + Unpin + Send>(
        &self,
        epoch: i64,
        alias: String,
        connect: impl Future<Output = Result<T>>,
    ) -> Result<MailBindingStatus> {
        let access = self.mail_access(epoch)?;
        let alias = normalize_alias(alias)?;
        if matching_sender(&access.credential.email, &access.credential.aliases, &alias).is_some() {
            access.gate().await?;
            return Ok(access.current()?.status());
        }
        Imap::login_as(connect, &access, &alias).await?;
        let mut state = access.current()?;
        let credential = state
            .credential
            .as_mut()
            .ok_or_else(UbaaError::shared_account_conflict)?;
        if !credential.aliases.contains(&alias) {
            credential.aliases.push(alias);
        }
        Ok(state.status())
    }

    /// # Errors
    /// 绑定已变化或地址无效时返回错误。
    pub fn remove_mail_alias(&self, epoch: i64, alias: String) -> Result<MailBindingStatus> {
        let access = self.mail_access(epoch)?;
        let alias = normalize_alias(alias)?;
        let mut state = access.current()?;
        let credential = state
            .credential
            .as_mut()
            .ok_or_else(UbaaError::shared_account_conflict)?;
        credential.aliases.retain(|a| a != &alias);
        Ok(state.status())
    }

    /// # Errors
    /// 缓存清理失败时返回错误，内存凭据仍会清除。
    pub fn clear_mail_credential(&self) -> Result<MailBindingStatus> {
        self.replace_mail(&mut self.mail_state(), None)
    }

    #[must_use]
    pub fn has_mail_credential(&self) -> bool {
        self.mail_state().credential.is_some() && self.mail_fence().is_ok()
    }

    #[must_use]
    pub fn mail_binding_status(&self) -> MailBindingStatus {
        let state = self.mail_state();
        let mut status = state.status();
        if self.mail_fence().is_err() {
            status.bound = false;
            status.email = None;
            status.aliases.clear();
        }
        status
    }

    /// 通过 IMAP 登录后再替换原有绑定。
    /// # Errors
    /// 验证失败、账号或绑定变化、清理失败时返回错误。
    pub async fn verify_and_bind_mail_credential(
        &self,
        email: String,
        password: Zeroizing<String>,
    ) -> Result<MailBindingStatus> {
        let candidate = credential(email, password, Vec::new())?;
        let access = {
            let state = self.mail_state();
            MailAccess {
                client: self,
                fence: self.mail_fence()?,
                epoch: state.mail_binding_epoch,
                credential: candidate.clone(),
            }
        };
        access.imap().await?;
        self.replace_mail(&mut *access.current()?, Some(candidate))
    }

    /// # Errors
    /// 绑定无效、访问受限或邮箱读取失败时返回错误。
    pub async fn mail_folders(&self, epoch: i64) -> Result<Vec<MailFolder>> {
        let access = self.mail_access(epoch)?;
        let fence = self.repository.begin_fence().ok().flatten();
        let folders = access.imap().await?.folders().await?;
        access.publish(
            fence.as_ref(),
            CacheQuery::MailFolders,
            CachePayload::MailFolders(folders.clone()),
        )?;
        Ok(folders)
    }

    /// 仅缓存未检索的收件箱首屏。
    /// # Errors
    /// 绑定无效、访问受限或邮箱读取失败时返回错误。
    pub async fn mail_list(&self, epoch: i64, query: &MailQuery) -> Result<MailInboxSnapshot> {
        let access = self.mail_access(epoch)?;
        let cache = query.folder.eq_ignore_ascii_case("INBOX")
            && query.before_uid.is_none()
            && query.keyword.is_none();
        let fence = if cache {
            self.repository.begin_fence().ok().flatten()
        } else {
            None
        };
        let page = access.imap().await?.page(query).await?;
        if cache {
            access.publish(
                fence.as_ref(),
                CacheQuery::MailInboxSnapshot,
                CachePayload::MailInboxSnapshot(page.clone()),
            )?;
        }
        let mut state = access.current()?;
        state.bodies.retain(|m| {
            let t = &m.detail.envelope.target;
            t.folder != page.folder || t.uid_validity == page.uid_validity
        });
        Ok(page)
    }

    /// 默认自动读取 5 MiB，助手可指定 10 MiB。标已读须显式调用标记接口。
    /// # Errors
    /// 目标失效、访问受限或邮件解析失败时返回错误。
    pub async fn mail_detail(
        &self,
        epoch: i64,
        target: &MailTarget,
        auto_fetch_limit: Option<u32>,
        allow_large: bool,
    ) -> Result<MailDetail> {
        let access = self.mail_access(epoch)?;
        let limit = if allow_large {
            MAX_BYTES
        } else {
            auto_fetch_limit
                .unwrap_or(5 * 1024 * 1024)
                .min(10 * 1024 * 1024)
        };
        Ok(access.load(target, limit).await?.detail.clone())
    }

    /// # Errors
    /// 目标失效、访问受限或邮件头读取失败时返回错误。
    pub async fn mail_reply_template(
        &self,
        epoch: i64,
        target: &MailTarget,
        reply_all: bool,
    ) -> Result<MailReplyTemplate> {
        let access = self.mail_access(epoch)?;
        let reply = access.imap().await?.reply(target, reply_all).await?;
        drop(access.current()?);
        Ok(reply)
    }

    /// # Errors
    /// 目标失效、访问受限或标记失败时返回错误。
    pub async fn mail_set_seen(&self, epoch: i64, target: &MailTarget, value: bool) -> Result<()> {
        self.mail_access(epoch)?.flag(target, "\\Seen", value).await
    }

    /// # Errors
    /// 目标失效、访问受限或标记失败时返回错误。
    pub async fn mail_set_flagged(
        &self,
        epoch: i64,
        target: &MailTarget,
        value: bool,
    ) -> Result<()> {
        self.mail_access(epoch)?
            .flag(target, "\\Flagged", value)
            .await
    }

    /// # Errors
    /// 账号或目标无效、无法选择文件夹时返回错误。
    pub async fn mail_move_to_trash(
        &self,
        epoch: i64,
        target: &MailTarget,
    ) -> Result<MailTrashOutcome> {
        self.mail_access(epoch)?.imap().await?.trash(target).await
    }

    /// # Errors
    /// 准备或保存失败时返回错误，结果未知时应先刷新草稿箱。
    pub async fn mail_save_draft(
        &self,
        epoch: i64,
        request: &MailComposeRequest,
    ) -> Result<MailDraftSaved> {
        let access = self.mail_access(epoch)?;
        let sender = resolve_sender(&access.credential, request.from.as_deref())?;
        let mut imap = access.imap().await?;
        let reply = if let Some(target) = &request.reply_to_target {
            Some(imap.reply(target, request.reply_all).await?)
        } else {
            None
        };
        let prepared = smtp::compose(&sender, request, reply.as_ref(), true).await?;
        imap.draft(&prepared.bytes).await
    }

    /// # Errors
    /// 提交前失败或被明确拒收时返回错误。提交后的不确定结果由状态表示。
    pub async fn mail_send(
        &self,
        epoch: i64,
        request: &MailComposeRequest,
    ) -> Result<MailSendOutcome> {
        let access = self.mail_access(epoch)?;
        let message = access.prepare_send(request).await?;
        let stream = connect_mail_tls("smtp.buaa.edu.cn", 465);
        let uncertain = smtp::deliver(stream, &access, &message).await?;
        if let Some(outcome) = uncertain {
            access.invalidate(None, true);
            return Ok(outcome);
        }
        let status = match access.imap().await {
            Ok(mut imap) => imap.save_sent(&message.id, &message.bytes).await,
            Err(_) => MailSendStatus::SentCopyUncertain,
        };
        access.invalidate(None, true);
        Ok(MailSendOutcome {
            status,
            message_id: format!("<{}>", message.id),
        })
    }

    /// 将附件保存到宿主指定的新文件。
    /// # Errors
    /// 目标或索引失效、邮件超限、访问受限或文件写入失败时返回错误。
    pub async fn mail_download_attachment(
        &self,
        epoch: i64,
        target: &MailTarget,
        index: u32,
        path: &Path,
    ) -> Result<()> {
        use tokio::io::AsyncWriteExt;
        let access = self.mail_access(epoch)?;
        let entry = access.load(target, MAX_BYTES).await?;
        if entry.detail.truncated_due_to_size {
            return Err(UbaaError::invalid_input("整封邮件超过 20 MiB"));
        }
        let bytes = entry
            .files
            .get(index as usize)
            .ok_or_else(|| UbaaError::invalid_input("附件索引无效"))?;
        drop(access.current()?);
        let mut file = tokio::fs::File::create_new(path)
            .await
            .map_err(|_| UbaaError::invalid_input("无法新建附件文件"))?;
        let result = async {
            file.write_all(bytes).await?;
            file.flush().await
        }
        .await
        .map_err(|_| UbaaError::business_unavailable("附件保存失败"))
        .and_then(|()| access.current().map(drop));
        if result.is_err() {
            drop(file);
            let _ = tokio::fs::remove_file(path).await;
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::facade::{
        AccountKey, CacheLimits, NetworkState, OfflineRepository,
        testing::{PanicTransport, TestProbe},
    };
    use crate::session::EncryptedFileSessionStore;

    fn sqlite_client(dir: &std::path::Path) -> UbaaClient {
        let client = UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            EncryptedFileSessionStore::fixture(dir).unwrap(),
            None,
            TestProbe::Fixed(NetworkState::Unknown),
        )
        .unwrap();
        client.bind_account_fence_with_diagnostics(
            Some(AccountFence::new(1)),
            Some("fixture".into()),
        );
        client.bind_sqlite_repository(
            OfflineRepository::open(
                dir,
                "0123456789abcdef0123456789abcdef",
                &AccountKey::from_bytes([9; 32]),
                CacheLimits::default(),
            )
            .unwrap(),
        );
        client
    }

    #[test]
    fn 恢复邮箱与编辑别名保留正文且仅真实换绑解绑和认证失败推进代次() {
        use crate::facade::{OfflineCache, ValueDomain};
        let dir = ubaa_test_support::test_temp_dir("mail_epoch").unwrap();
        let cache = OfflineCache::open(
            &dir,
            "0123456789abcdef0123456789abcdef",
            "fixture",
            &AccountKey::from_bytes([9; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let user = cache.user_db().unwrap();
        user.advance_mail_binding_epoch().unwrap();
        let client = sqlite_client(&dir);
        client.bind_offline_cache(&cache).unwrap();
        let check = |epoch: i64| {
            assert_eq!(client.mail_binding_status().binding_epoch, epoch);
            assert_eq!(user.mail_binding_epoch().unwrap().cast_signed(), epoch);
        };
        let restore = |password: &str, aliases| {
            client
                .set_mail_credential("me@buaa.edu.cn".into(), password.to_owned().into(), aliases)
                .unwrap()
        };
        check(1);
        restore("fixture", vec![]);
        check(1);
        let access = client.mail_access(1).unwrap();
        client.mail_state().insert(Arc::new(Stored {
            detail: MailDetail::default(),
            files: vec![],
        }));
        user.write_value(
            ValueDomain::PrivatePreferences,
            "mail_aliases",
            &serde_json::json!(["alias@buaa.edu.cn"]),
            1,
        )
        .unwrap();
        let status = restore("fixture", vec!["alias@buaa.edu.cn".into()]);
        assert_eq!(status.aliases, ["alias@buaa.edu.cn"]);
        check(1);
        assert_eq!(client.mail_state().bodies.len(), 1);
        let _ = access.auth_failed();
        check(2);
        assert!(!client.has_mail_credential());
        restore("fixture", vec![]);
        restore("replacement", vec![]);
        check(3);
        client.clear_mail_credential().unwrap();
        check(4);
        user.record_secret_changed("mail_password", true, 10)
            .unwrap();
        restore("synced", vec![]);
        check(5);
    }

    fn save_inbox(client: &UbaaClient) {
        let fence = client.repository.begin_fence().unwrap().unwrap();
        client
            .persist_read_cache(
                Some(&fence),
                ConnectionMode::Direct,
                CacheQuery::MailInboxSnapshot,
                CachePayload::MailInboxSnapshot(MailInboxSnapshot {
                    folder: "INBOX".into(),
                    uid_validity: 42,
                    total_count: 0,
                    unread_count: 0,
                    items: vec![],
                    next_before_uid: None,
                }),
                CacheWriteMode::ReplaceComplete,
            )
            .unwrap();
        assert!(has_inbox(client));
    }

    fn has_inbox(client: &UbaaClient) -> bool {
        client
            .read_cached_query(CacheQuery::MailInboxSnapshot)
            .unwrap()
            .is_some()
    }

    #[test]
    fn 重启恢复和同址更新保留快照而换绑与解绑清除快照() {
        let dir = ubaa_test_support::test_temp_dir("mail_restore").unwrap();
        let bind = |c: &UbaaClient, email: &str| {
            c.set_mail_credential(email.into(), "fixture".to_string().into(), Vec::new())
                .unwrap()
        };
        let first = sqlite_client(&dir);
        bind(&first, "me@buaa.edu.cn");
        save_inbox(&first);
        drop(first);
        let c = sqlite_client(&dir);
        bind(&c, "me@buaa.edu.cn");
        assert!(has_inbox(&c));
        bind(&c, "ME@buaa.edu.cn");
        assert!(has_inbox(&c));
        bind(&c, "next@buaa.edu.cn");
        assert!(!has_inbox(&c));
        save_inbox(&c);
        c.clear_mail_credential().unwrap();
        assert!(!has_inbox(&c));
    }

    #[tokio::test]
    async fn 验证和移除别名保留绑定代次与离线快照() {
        use tokio::io::{AsyncReadExt, AsyncWriteExt, duplex};
        let dir = ubaa_test_support::test_temp_dir("mail_alias").unwrap();
        let c = sqlite_client(&dir);
        let restore = |aliases| {
            c.set_mail_credential(
                "me@buaa.edu.cn".into(),
                "fixture".to_string().into(),
                aliases,
            )
        };
        let initial = restore(vec![
            "ME@buaa.edu.cn".into(),
            "a@BUAA.edu.cn".into(),
            "A@buaa.edu.cn".into(),
        ])
        .unwrap();
        assert_eq!(initial.aliases, ["a@buaa.edu.cn"]);
        let epoch = initial.binding_epoch;
        save_inbox(&c);
        assert!(restore(vec!["other@example.org".into()]).is_err());
        for known in ["ME@buaa.edu.cn", "A@buaa.edu.cn"] {
            assert_eq!(
                c.verify_and_add_mail_alias(epoch, known.into())
                    .await
                    .unwrap(),
                initial
            );
        }
        for (alias, response) in [
            ("bad", "NO [AUTHENTICATIONFAILED] denied"),
            ("new", "OK success"),
        ] {
            let (a, mut b) = duplex(1024);
            b.write_all(format!("* OK ready\r\nM1 {response}\r\n").as_bytes())
                .await
                .unwrap();
            let result = c
                .verify_mail_alias(
                    epoch,
                    format!("{alias}@BUAA.edu.cn"),
                    std::future::ready(Ok(a)),
                )
                .await;
            let mut command = String::new();
            b.read_to_string(&mut command).await.unwrap();
            assert_eq!(
                command,
                format!("M1 LOGIN \"{alias}@buaa.edu.cn\" \"fixture\"\r\n")
            );
            if alias == "bad" {
                assert_eq!(
                    result.unwrap_err().message,
                    "该别名邮箱验证失败，请确认属于当前账号"
                );
                assert_eq!(c.mail_binding_status(), initial);
            } else {
                let status = result.unwrap();
                assert_eq!(status.binding_epoch, epoch);
                assert_eq!(status.aliases, ["a@buaa.edu.cn", "new@buaa.edu.cn"]);
            }
            assert!(has_inbox(&c));
        }
        assert!(
            c.remove_mail_alias(epoch + 1, "new@buaa.edu.cn".into())
                .is_err()
        );
        assert_eq!(
            c.remove_mail_alias(epoch, "NEW@buaa.edu.cn".into())
                .unwrap(),
            initial
        );
        assert!(has_inbox(&c));
    }

    #[tokio::test]
    async fn 别名验证期间重绑丢弃旧登录结果() {
        use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, duplex};
        let dir = ubaa_test_support::test_temp_dir("mail_alias_rebind").unwrap();
        let c = sqlite_client(&dir);
        let bind = |email: &str| {
            c.set_mail_credential(email.into(), "fixture".to_string().into(), vec![])
                .unwrap()
        };
        let epoch = bind("me@buaa.edu.cn").binding_epoch;
        let (a, b) = duplex(1024);
        let (result, current) = tokio::join!(
            c.verify_mail_alias(epoch, "alias@buaa.edu.cn".into(), std::future::ready(Ok(a))),
            async {
                let mut b = BufReader::new(b);
                b.get_mut().write_all(b"* OK ready\r\n").await.unwrap();
                b.read_line(&mut String::new()).await.unwrap();
                let current = bind("next@buaa.edu.cn");
                b.get_mut().write_all(b"M1 OK done\r\n").await.unwrap();
                current
            }
        );
        assert!(result.is_err());
        assert_eq!(c.mail_binding_status(), current);
    }

    #[tokio::test]
    async fn 登录临时故障保留绑定与快照直到明确认证失败() {
        use tokio::io::{AsyncWriteExt, duplex};
        let dir = ubaa_test_support::test_temp_dir("mail_auth").unwrap();
        let c = sqlite_client(&dir);
        let binding = c
            .set_mail_credential(
                "me@buaa.edu.cn".into(),
                "fixture".to_string().into(),
                Vec::new(),
            )
            .unwrap();
        save_inbox(&c);
        let access = c.mail_access(binding.binding_epoch).unwrap();
        for (reply, keep) in [
            ("NO [UNAVAILABLE] busy", true),
            ("NO [INUSE] busy", true),
            ("NO [TRYCREATE] busy", true),
            ("BAD invalid", true),
            ("NO [AUTHENTICATIONFAILED] denied", false),
        ] {
            let (a, mut b) = duplex(1024);
            b.write_all(format!("* OK ready\r\nM1 {reply}\r\n").as_bytes())
                .await
                .unwrap();
            let err = Imap::login(std::future::ready(Ok(a)), &access)
                .await
                .err()
                .unwrap();
            assert_eq!(err.code, crate::error::ErrorCode::BusinessRejected);
            assert_eq!(c.has_mail_credential(), keep, "{reply}");
            assert_eq!(has_inbox(&c), keep, "{reply}");
        }
    }

    #[test]
    fn 清理缓存保留邮箱绑定而清理运行时撤销绑定() {
        let dir = ubaa_test_support::test_temp_dir("mail_clear").unwrap();
        let client = sqlite_client(&dir);
        let binding = client
            .set_mail_credential(
                "me@buaa.edu.cn".into(),
                "fixture".to_string().into(),
                Vec::new(),
            )
            .unwrap();
        let cache_body = || {
            client.mail_state().insert(Arc::new(Stored {
                detail: MailDetail::default(),
                files: vec![],
            }));
            assert_eq!(client.mail_state().bodies.len(), 1);
        };
        cache_body();
        client.clear_cache().unwrap();
        assert!(client.mail_state().bodies.is_empty());
        assert_eq!(client.mail_binding_status(), binding);

        cache_body();
        client.clear_runtime_memory();
        let state = client.mail_state();
        assert!(state.credential.is_none());
        assert!(state.bodies.is_empty());
        assert!(state.status().binding_epoch > binding.binding_epoch);
    }

    #[tokio::test]
    async fn 共享句柄重绑后拒绝旧目标并撤销迟到写回() {
        let dir = ubaa_test_support::test_temp_dir("mail_rebind").unwrap();
        let client = sqlite_client(&dir);
        let bind = |email: &str| {
            client
                .set_mail_credential(email.into(), "fixture".to_string().into(), Vec::new())
                .unwrap()
                .binding_epoch
        };
        let old = bind("first@buaa.edu.cn");
        let other = client.clone_shared_handle();
        let access = other.mail_access(old).unwrap();
        let fence = client.repository.begin_fence().unwrap().unwrap();
        let write = || {
            client.persist_read_cache(
                Some(&fence),
                ConnectionMode::Direct,
                CacheQuery::MailFolders,
                CachePayload::MailFolders(vec![]),
                CacheWriteMode::ReplaceComplete,
            )
        };
        write().unwrap();
        let read = || client.read_cached_query(CacheQuery::MailFolders).unwrap();
        assert!(read().is_some());
        let target = MailTarget {
            folder: "INBOX".into(),
            uid_validity: 1,
            uid: 2,
        };
        let mut detail = MailDetail::default();
        detail.envelope.target = target.clone();
        detail.plain_text = "fixture".into();
        client.mail_state().insert(Arc::new(Stored {
            detail,
            files: vec![vec![1, 2]],
        }));
        assert_eq!(
            other
                .mail_detail(old, &target, None, false)
                .await
                .unwrap()
                .plain_text,
            "fixture"
        );
        let path = dir.join("file");
        other
            .mail_download_attachment(old, &target, 0, &path)
            .await
            .unwrap();
        assert_eq!(std::fs::read(path).unwrap(), [1, 2]);
        let new = bind("next@buaa.edu.cn");
        assert!(new > old);
        assert!(access.gate().await.is_err());
        assert!(other.mail_access(old).is_err());
        assert_eq!(other.mail_state().bodies.len(), 0);
        assert!(read().is_none());
        let _ = write();
        assert!(read().is_none());
        client.bind_account_fence(Some(AccountFence::new(2)));
        assert!(!other.has_mail_credential());
        assert!(other.mail_binding_status().binding_epoch > new);
    }
}
