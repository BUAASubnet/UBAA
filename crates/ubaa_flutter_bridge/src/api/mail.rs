//! 校园邮箱只通过直连访问。邮件目标与写信页沿用创建时的绑定代次。
#![allow(clippy::missing_errors_doc)]
use super::{
    client::{BridgeClient, BridgeError, BridgeErrorCode},
    mirrors::{
        ConnectionMode, ErrorKind, MailBindingStatus, MailComposeRequest, MailDetail,
        MailDraftSaved, MailFolder, MailInboxSnapshot, MailQuery, MailReplyTemplate,
        MailSendOutcome, MailTarget, MailTrashOutcome,
    },
    read::{BridgeReadMeta, BridgeReadMode},
};
use std::{path::Path, sync::Arc};
use ubaa_core::facade::{self as core, AccountFence, CachePayload, CacheQuery, UbaaClient};
use zeroize::Zeroizing;

struct MailSession {
    client: Arc<UbaaClient>,
    fence: AccountFence,
}
fn changed() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::OperationConflict,
        ErrorKind::Input,
        false,
        "账号或邮箱绑定已变化，请刷新",
    )
}
fn direct(error: core::UbaaError) -> BridgeError {
    BridgeError::from_core(error, Some(ConnectionMode::Direct))
}
impl MailSession {
    fn open(bridge: &BridgeClient) -> Result<Self, BridgeError> {
        let session = Self {
            fence: bridge.account_fence(),
            client: bridge.current_client()?,
        };
        session.check()?;
        Ok(session)
    }
    fn check(&self) -> Result<(), BridgeError> {
        self.fence
            .check()
            .map_err(|error| BridgeError::from_core(error, None))?;
        if !self
            .client
            .account_fence()
            .is_some_and(|current| current.same_scope(&self.fence))
        {
            return Err(changed());
        }
        Ok(())
    }
    fn check_binding(&self, epoch: i64) -> Result<(), BridgeError> {
        self.check()?;
        let status = self.client.mail_binding_status();
        if status.binding_epoch != epoch || !status.bound {
            return Err(changed());
        }
        Ok(())
    }
    fn read<T>(&self, epoch: i64, result: core::Result<T>) -> Result<T, BridgeError> {
        let data = result.map_err(direct)?;
        self.check_binding(epoch)?;
        Ok(data)
    }
    // SMTP 已投递后，保存副本的 IMAP 登录可能使邮箱绑定失效。保留 Core 的发送终态。
    fn write<T>(&self, result: core::Result<T>) -> Result<T, BridgeError> {
        let data = result.map_err(direct)?;
        self.check().map_err(|_| {
            direct(core::UbaaError::outcome_unknown(
                "账号已变化，请核对写入结果，勿重复提交",
            ))
        })?;
        Ok(data)
    }
    fn mode(&self, mode: BridgeReadMode, epoch: i64) -> Result<(), BridgeError> {
        if mode == BridgeReadMode::WebVpn {
            return Err(BridgeError::local(
                BridgeErrorCode::Unsupported,
                ErrorKind::Input,
                false,
                "校园邮箱仅支持直连",
            ));
        }
        self.check_binding(epoch)
    }
}

impl BridgeClient {
    /// 恢复当前账号安全存储中的专用密码，不发起网络请求。
    pub fn mail_set_credential(
        &self,
        email: String,
        password: String,
        aliases: Vec<String>,
    ) -> Result<MailBindingStatus, BridgeError> {
        let password = Zeroizing::new(password);
        let session = MailSession::open(self)?;
        let status = session
            .client
            .set_mail_credential(email, password, aliases)
            .map_err(|e| BridgeError::from_core(e, None))?;
        session.check()?;
        Ok(status)
    }

    pub async fn mail_add_alias(
        &self,
        binding_epoch: i64,
        alias: String,
    ) -> Result<MailBindingStatus, BridgeError> {
        let session = MailSession::open(self)?;
        let result = session
            .client
            .verify_and_add_mail_alias(binding_epoch, alias)
            .await;
        session.read(binding_epoch, result)
    }

    pub fn mail_remove_alias(
        &self,
        binding_epoch: i64,
        alias: String,
    ) -> Result<MailBindingStatus, BridgeError> {
        let session = MailSession::open(self)?;
        let status = session
            .client
            .remove_mail_alias(binding_epoch, alias)
            .map_err(|e| BridgeError::from_core(e, None))?;
        session.check_binding(binding_epoch)?;
        Ok(status)
    }

    pub fn mail_clear_credential(&self) -> Result<MailBindingStatus, BridgeError> {
        let session = MailSession::open(self)?;
        let status = session
            .client
            .clear_mail_credential()
            .map_err(|e| BridgeError::from_core(e, None))?;
        session.check()?;
        Ok(status)
    }

    pub fn mail_binding_status(&self) -> Result<MailBindingStatus, BridgeError> {
        let session = MailSession::open(self)?;
        let status = session.client.mail_binding_status();
        session.check()?;
        Ok(status)
    }

    pub async fn mail_verify_and_bind(
        &self,
        email: String,
        password: String,
    ) -> Result<MailBindingStatus, BridgeError> {
        let password = Zeroizing::new(password);
        let session = MailSession::open(self)?;
        let status = session
            .client
            .verify_and_bind_mail_credential(email, password)
            .await
            .map_err(direct)?;
        session.check_binding(status.binding_epoch)?;
        Ok(status)
    }

    pub async fn mail_folders(
        &self,
        binding_epoch: i64,
        mode: BridgeReadMode,
    ) -> Result<Option<(Vec<MailFolder>, BridgeReadMeta)>, BridgeError> {
        let session = MailSession::open(self)?;
        session.mode(mode, binding_epoch)?;
        if mode == BridgeReadMode::Cached {
            let result = self
                .cached(CacheQuery::MailFolders, |payload| match payload {
                    CachePayload::MailFolders(folders) => Some(folders),
                    _ => None,
                })
                .await?;
            session.check_binding(binding_epoch)?;
            return Ok(result);
        }
        let data = session.read(
            binding_epoch,
            session.client.mail_folders(binding_epoch).await,
        )?;
        Ok(Some((data, BridgeReadMeta::pinned(ConnectionMode::Direct))))
    }

    pub async fn mail_list(
        &self,
        binding_epoch: i64,
        query: MailQuery,
        mode: BridgeReadMode,
    ) -> Result<Option<(MailInboxSnapshot, BridgeReadMeta)>, BridgeError> {
        let session = MailSession::open(self)?;
        session.mode(mode, binding_epoch)?;
        if mode == BridgeReadMode::Cached {
            if !query.folder.eq_ignore_ascii_case("INBOX")
                || query.before_uid.is_some()
                || query.keyword.is_some()
            {
                return Ok(None);
            }
            let result = self
                .cached(CacheQuery::MailInboxSnapshot, |payload| match payload {
                    CachePayload::MailInboxSnapshot(page) => Some(page),
                    _ => None,
                })
                .await?;
            session.check_binding(binding_epoch)?;
            return Ok(result);
        }
        let data = session.read(
            binding_epoch,
            session.client.mail_list(binding_epoch, &query).await,
        )?;
        Ok(Some((data, BridgeReadMeta::pinned(ConnectionMode::Direct))))
    }

    pub async fn mail_detail(
        &self,
        binding_epoch: i64,
        target: MailTarget,
        allow_large: bool,
    ) -> Result<MailDetail, BridgeError> {
        let session = MailSession::open(self)?;
        session.read(
            binding_epoch,
            session
                .client
                .mail_detail(binding_epoch, &target, None, allow_large)
                .await,
        )
    }

    pub async fn mail_reply_template(
        &self,
        binding_epoch: i64,
        target: MailTarget,
        reply_all: bool,
    ) -> Result<MailReplyTemplate, BridgeError> {
        let session = MailSession::open(self)?;
        session.read(
            binding_epoch,
            session
                .client
                .mail_reply_template(binding_epoch, &target, reply_all)
                .await,
        )
    }

    pub async fn mail_download_attachment(
        &self,
        binding_epoch: i64,
        target: MailTarget,
        index: u32,
        path: String,
    ) -> Result<(), BridgeError> {
        let session = MailSession::open(self)?;
        session.read(
            binding_epoch,
            session
                .client
                .mail_download_attachment(binding_epoch, &target, index, Path::new(&path))
                .await,
        )
    }

    pub async fn mail_set_seen(
        &self,
        binding_epoch: i64,
        target: MailTarget,
        value: bool,
    ) -> Result<(), BridgeError> {
        let session = MailSession::open(self)?;
        session.write(
            session
                .client
                .mail_set_seen(binding_epoch, &target, value)
                .await,
        )
    }
    pub async fn mail_set_flagged(
        &self,
        binding_epoch: i64,
        target: MailTarget,
        value: bool,
    ) -> Result<(), BridgeError> {
        let session = MailSession::open(self)?;
        session.write(
            session
                .client
                .mail_set_flagged(binding_epoch, &target, value)
                .await,
        )
    }
    pub async fn mail_move_to_trash(
        &self,
        binding_epoch: i64,
        target: MailTarget,
    ) -> Result<MailTrashOutcome, BridgeError> {
        let session = MailSession::open(self)?;
        session.write(
            session
                .client
                .mail_move_to_trash(binding_epoch, &target)
                .await,
        )
    }
    pub async fn mail_send(
        &self,
        binding_epoch: i64,
        request: MailComposeRequest,
    ) -> Result<MailSendOutcome, BridgeError> {
        let session = MailSession::open(self)?;
        session.write(session.client.mail_send(binding_epoch, &request).await)
    }
    pub async fn mail_save_draft(
        &self,
        binding_epoch: i64,
        request: MailComposeRequest,
    ) -> Result<MailDraftSaved, BridgeError> {
        let session = MailSession::open(self)?;
        session.write(
            session
                .client
                .mail_save_draft(binding_epoch, &request)
                .await,
        )
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use ubaa_core::facade::testing::{EncryptedFileSessionStore, PanicTransport, TestProbe};

    fn mailbox() -> (BridgeClient, AccountFence) {
        let dir = ubaa_test_support::test_temp_dir("bridge_mail").unwrap();
        let client = UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            EncryptedFileSessionStore::fixture(&dir).unwrap(),
            None,
            TestProbe::Never,
        )
        .unwrap();
        let fence = AccountFence::new(1);
        client.bind_account_fence(Some(fence.clone()));
        (BridgeClient::from_core(client), fence)
    }

    #[tokio::test]
    async fn 恢复别名和移除别名沿用当前绑定代次() {
        let (bridge, _) = mailbox();
        let epoch = bridge
            .mail_set_credential(
                "me@buaa.edu.cn".into(),
                "synthetic-only".into(),
                vec!["Alias@buaa.edu.cn".into()],
            )
            .unwrap()
            .binding_epoch;
        assert!(
            bridge
                .mail_remove_alias(epoch - 1, "alias@buaa.edu.cn".into())
                .is_err()
        );
        let status = bridge
            .mail_add_alias(epoch, "ALIAS@buaa.edu.cn".into())
            .await
            .unwrap();
        assert_eq!(status.aliases, ["alias@buaa.edu.cn"]);
        let removed = bridge
            .mail_remove_alias(epoch, "alias@buaa.edu.cn".into())
            .unwrap();
        assert_eq!(removed.aliases, Vec::<String>::new());
        assert_eq!(removed.binding_epoch, epoch);
    }

    #[tokio::test]
    async fn 重绑拒绝旧目标和过期缓存且错误不含凭据() {
        let (bridge, fence) = mailbox();
        let secret = "synthetic-only";
        let error = bridge
            .mail_verify_and_bind("Cookie: fixture".into(), secret.into())
            .await
            .unwrap_err();
        for text in [
            &error.message,
            error.diagnostic_json.as_deref().unwrap_or_default(),
        ] {
            assert!(
                !text.contains(secret) && !text.contains("Cookie") && !text.contains("fixture")
            );
        }
        let bind = |name: &str| {
            bridge
                .mail_set_credential(format!("{name}@buaa.edu.cn"), secret.into(), Vec::new())
                .ok()
                .unwrap()
                .binding_epoch
        };
        let old = bind("first");
        let epoch = bind("second");
        assert!(epoch > old);
        assert!(
            bridge
                .mail_folders(old, BridgeReadMode::Cached)
                .await
                .is_err()
        );
        assert!(
            bridge
                .mail_detail(old, MailTarget::default(), false)
                .await
                .is_err()
        );
        assert_eq!(
            bridge
                .mail_folders(epoch, BridgeReadMode::WebVpn)
                .await
                .unwrap_err()
                .code,
            BridgeErrorCode::Unsupported
        );
        let query = MailQuery {
            folder: "INBOX".into(),
            limit: 20,
            before_uid: None,
            keyword: Some("通知".into()),
        };
        assert!(matches!(
            bridge.mail_list(epoch, query, BridgeReadMode::Cached).await,
            Ok(None)
        ));
        let session = MailSession::open(&bridge).ok().unwrap();
        assert!(matches!(
            session.write(Ok(core::MailSendStatus::OutcomeUnknown)),
            Ok(core::MailSendStatus::OutcomeUnknown)
        ));
        bridge.mail_clear_credential().unwrap();
        let sent = MailSendOutcome {
            status: core::MailSendStatus::SentCopyUncertain,
            message_id: "fixture".into(),
        };
        assert_eq!(session.write(Ok(sent.clone())).unwrap(), sent);
        fence.revoke();
        assert!(bridge.mail_clear_credential().is_err());
        assert!(bridge.mail_binding_status().is_err());
        assert_eq!(
            session.write(Ok(())).unwrap_err().code,
            BridgeErrorCode::OutcomeUnknown
        );
    }
}
