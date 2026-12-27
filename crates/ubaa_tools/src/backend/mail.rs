//! 校园邮箱只读查询和经确认的写操作。
use super::{
    BackendInner, CampusBackend, CampusClient, CampusFacts, CampusOutcome, CampusWrite,
    PreparedWrite, ReadError, ReadQuery, ReadResult,
};
use ubaa_core::facade::{
    ErrorCode, MailBindingStatus, MailComposeRequest, MailSendStatus, MailTarget, UbaaClient,
};

#[derive(Clone)]
pub enum MailWriteChange {
    Send {
        binding_epoch: i64,
        request: MailComposeRequest,
    },
    SaveDraft {
        binding_epoch: i64,
        request: MailComposeRequest,
    },
}

impl CampusBackend {
    /// # Errors
    /// 账号或会话代次已变化时返回错误。此查询只读取本机绑定状态。
    pub fn mail_binding_status(
        &self,
        account: &str,
        generation: u64,
    ) -> ReadResult<MailBindingStatus> {
        match &self.0 {
            BackendInner::Live(source) => {
                Ok(source(account, generation)?.client.mail_binding_status())
            }
            #[cfg(any(test, feature = "test-support"))]
            BackendInner::Stub(_, status) => Ok(status()),
        }
    }
}

impl MailWriteChange {
    pub(super) fn prepare(
        self: Box<Self>,
        status: &MailBindingStatus,
    ) -> ReadResult<PreparedWrite> {
        let (epoch, action, consequence) = match self.as_ref() {
            Self::Send { binding_epoch, .. } => (*binding_epoch, "确认发送", "发送后不可撤回"),
            Self::SaveDraft { binding_epoch, .. } => {
                (*binding_epoch, "确认存草稿", "仅保存至草稿箱，不发送")
            }
        };
        if !status.bound || status.binding_epoch != epoch {
            return Err(ReadError::Stale);
        }
        Ok(PreparedWrite {
            command: CampusWrite::Mail(self),
            action_label: action.into(),
            target: "校园邮箱".into(),
            consequence: consequence.into(),
            conflicts: vec![],
            baseline: None,
        })
    }
}

impl CampusClient {
    pub(super) async fn read_mail(&self, query: ReadQuery) -> ReadResult<CampusFacts> {
        Ok(match query {
            ReadQuery::MailFolders => {
                CampusFacts::MailFolders(self.client.mail_folders(self.mail_epoch(None)).await?)
            }
            ReadQuery::MailList(query) => {
                let binding_epoch = self.mail_epoch(None);
                let page = self.client.mail_list(binding_epoch, &query).await?;
                CampusFacts::MailList {
                    binding_epoch,
                    page,
                }
            }
            ReadQuery::MailDetail {
                target,
                binding_epoch,
                allow_large,
            } => CampusFacts::MailDetail(Box::new(
                peek_detail(
                    self.client.as_ref(),
                    self.mail_epoch(binding_epoch),
                    &target,
                    allow_large,
                    UbaaClient::mail_detail,
                )
                .await?,
            )),
            ReadQuery::MailReplyTemplate {
                target,
                binding_epoch,
                reply_all,
            } => CampusFacts::MailReplyTemplate(
                self.client
                    .mail_reply_template(self.mail_epoch(binding_epoch), &target, reply_all)
                    .await?,
            ),
            ReadQuery::MaterializeMailAttachment {
                target,
                binding_epoch,
                attachment_index,
                dest_path,
            } => {
                self.client
                    .mail_download_attachment(
                        self.mail_epoch(binding_epoch),
                        &target,
                        attachment_index,
                        &dest_path,
                    )
                    .await?;
                let bytes = std::fs::metadata(dest_path)
                    .map_err(|_| ReadError::Unavailable)?
                    .len();
                CampusFacts::MaterializedFile { bytes }
            }
            _ => unreachable!(),
        })
    }
    fn mail_epoch(&self, epoch: Option<i64>) -> i64 {
        epoch.unwrap_or_else(|| self.client.mail_binding_status().binding_epoch)
    }

    pub(super) async fn commit_mail(&self, change: MailWriteChange) -> CampusOutcome {
        if !self.online {
            return CampusOutcome::Rejected(Some("当前离线，无法提交邮件".into()));
        }
        match change {
            MailWriteChange::Send {
                binding_epoch,
                request,
            } => match self.client.mail_send(binding_epoch, &request).await {
                Ok(outcome) => CampusOutcome::MailSend(outcome.status),
                Err(error) if error.code == ErrorCode::OutcomeUnknown => {
                    CampusOutcome::MailSend(MailSendStatus::OutcomeUnknown)
                }
                Err(error) => CampusOutcome::Rejected(Some(error.message)),
            },
            MailWriteChange::SaveDraft {
                binding_epoch,
                request,
            } => match self.client.mail_save_draft(binding_epoch, &request).await {
                Ok(_) => CampusOutcome::MailDraftSaved,
                Err(error) => super::write_error_outcome(&error),
            },
        }
    }
}

// 助手和 CLI 只读入口共用同一组 Core 参数。手动加载大邮件也不改变已读状态。
fn peek_detail<'a, C, R>(
    client: &'a C,
    epoch: i64,
    target: &'a MailTarget,
    allow_large: bool,
    read: impl FnOnce(&'a C, i64, &'a MailTarget, Option<u32>, bool) -> R,
) -> R {
    read(client, epoch, target, Some(10 * 1024 * 1024), allow_large)
}

#[test]
fn 工具详情只读且自动加载上限为十兆() {
    let target = MailTarget {
        folder: "INBOX".into(),
        uid_validity: 2,
        uid: 3,
    };
    for large in [false, true] {
        peek_detail(
            &(),
            7,
            &target,
            large,
            |(), epoch, t, limit, allow_large| {
                assert_eq!((epoch, t), (7, &target));
                assert_eq!(limit, Some(10 << 20));
                assert_eq!(allow_large, large);
            },
        );
    }
}
