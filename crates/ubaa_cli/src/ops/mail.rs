//! 校园邮箱操作使用当前绑定代次，保留 Core 返回的投递与移除结果。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{path::Path, sync::Arc};
use ubaa_core::facade::{
    ErrorCode, ErrorKind, MailBindingStatus, MailComposeAttachment, MailComposeRequest, MailDetail,
    MailDraftSaved, MailFolder, MailInboxSnapshot, MailQuery, MailReplyTemplate, MailSendOutcome,
    MailSendStatus, MailTarget, MailTrashOutcome, MailTrashStatus, UbaaError,
};
use zeroize::Zeroizing;

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        mail.auth.set, ["mail", "auth", "set"], "验证并保存邮箱客户端专用密码", Auth, false, None, set;
        mail.auth.status, ["mail", "auth", "status"], "查看邮箱绑定状态和已验证别名", MailRead, false, None, status;
        mail.auth.clear, ["mail", "auth", "clear"], "清除当前账号的邮箱绑定", Auth, true, None, clear;
        mail.alias.add, ["mail", "alias", "add"], "验证并保存邮箱别名", MailWrite, false, None, add_alias;
        mail.alias.remove, ["mail", "alias", "remove"], "移除邮箱别名", MailWrite, true, None, remove_alias;
        mail.folders, ["mail", "folders"], "列出邮件文件夹和未读数", MailRead, false, None, folders;
        mail.list, ["mail", "list"], "按 UID 倒序列邮件，保留 items[].target 供后续操作", MailRead, false, None, list;
        mail.search, ["mail", "search"], "按关键词搜邮件，使用 next_before_uid 翻页", MailRead, false, None, search;
        mail.read, ["mail", "read"], "按列表中的 target 读邮件，不改变未读状态", MailRead, false, None, read;
        mail.reply_template, ["mail", "reply-template"], "准备邮件回复的收件人、主题和引用，不发信", MailRead, false, None, reply_template;
        mail.attachment.download, ["mail", "attachment", "download"], "下载邮件附件到新文件", MailRead, false, None, download, writes_local;
        mail.mark_seen, ["mail", "mark-seen"], "设置邮件已读状态", MailWrite, false, None, mark_seen;
        mail.mark_flagged, ["mail", "mark-flagged"], "设置邮件星标", MailWrite, false, None, mark_flagged;
        mail.trash, ["mail", "trash"], "将邮件移至已删除文件夹", MailWrite, true, None, trash;
        mail.draft, ["mail", "draft"], "保存邮箱草稿，不发信", MailWrite, false, None, draft;
        mail.send, ["mail", "send"], "发送邮件，区分投递状态与副本保存结果，勿因副本失败重发", MailWrite, true, None, send;
    );
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Credential {
    /// 北航邮箱地址。
    email: String,
    /// 邮箱客户端专用密码，勿用统一认证密码。
    #[schemars(with = "String")]
    password: Zeroizing<String>,
}

async fn set(ctx: Context, input: Credential) -> Output<MailBindingStatus> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let status = bound
        .session
        .bind_mail(&bound.client, input.email, input.password)
        .await?;
    Ok(OpSuccess::new(status))
}

async fn status(ctx: Context, _: Empty) -> Output<MailBindingStatus> {
    let bound = ctx.bind_online(Binding::Read).await?;
    Ok(OpSuccess::new(bound.client.mail_binding_status()))
}

async fn clear(ctx: Context, _: Empty) -> Output<MailBindingStatus> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let status = bound.session.clear_mail(&bound.client).await?;
    Ok(OpSuccess::new(status))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Alias {
    /// 要验证或移除的邮箱别名地址。
    alias: String,
}

async fn add_alias(ctx: Context, input: Alias) -> Output<MailBindingStatus> {
    let result = ctx
        .run_mail_write(|client, epoch| async move {
            client.verify_and_add_mail_alias(epoch, input.alias).await
        })
        .await?;
    ctx.session().await?.save_mail_aliases(&result.data).await?;
    Ok(result)
}

async fn remove_alias(ctx: Context, input: Alias) -> Output<MailBindingStatus> {
    let result = ctx
        .run_mail_write(|client, epoch| async move { client.remove_mail_alias(epoch, input.alias) })
        .await?;
    ctx.session().await?.save_mail_aliases(&result.data).await?;
    Ok(result)
}

async fn folders(ctx: Context, _: Empty) -> Output<Vec<MailFolder>> {
    ctx.run_mail_read(|client, epoch| async move { client.mail_folders(epoch).await })
        .await
}

fn inbox() -> String {
    "INBOX".into()
}
const fn default_limit() -> u32 {
    20
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Page<K> {
    /// 取 `mail_folders` 的 `name`，默认 INBOX。
    #[serde(default = "inbox")]
    folder: String,
    /// 本次最多返回的邮件数，须为正数。
    #[serde(default = "default_limit")]
    limit: u32,
    /// 翻页沿用上次的 `next_before_uid`。
    before_uid: Option<u32>,
    /// 检索关键词，搜索时不能为空。
    keyword: K,
}

async fn list(ctx: Context, input: Page<Option<String>>) -> Output<MailInboxSnapshot> {
    query(ctx, input).await
}

async fn search(ctx: Context, input: Page<String>) -> Output<MailInboxSnapshot> {
    if input.keyword.trim().is_empty() {
        return Err(OpError::invalid("检索关键词不能为空"));
    }
    query(ctx, input).await
}

async fn query(ctx: Context, input: Page<impl Into<Option<String>>>) -> Output<MailInboxSnapshot> {
    let query = MailQuery {
        folder: input.folder,
        limit: input.limit,
        before_uid: input.before_uid,
        keyword: input.keyword.into(),
    };
    ctx.run_mail_read(|client, epoch| async move { client.mail_list(epoch, &query).await })
        .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Target {
    /// 取邮件列表 `items[].target.folder`。
    folder: String,
    /// 同一 `target` 的 `uid_validity`，文件夹变化后重新查询。
    uid_validity: u32,
    /// 同一 `target` 的 `uid`，勿用列表序号。
    uid: u32,
}

impl From<Target> for MailTarget {
    fn from(t: Target) -> Self {
        Self {
            folder: t.folder,
            uid_validity: t.uid_validity,
            uid: t.uid,
        }
    }
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Read {
    #[serde(flatten)]
    #[schemars(with = "Target")]
    target: MailTarget,
    /// 自动读取字节上限，默认 5 MiB，最多 10 MiB。
    auto_fetch_limit: Option<u32>,
    /// 允许超出自动读取上限的大邮件。
    #[serde(default)]
    allow_large: bool,
}
async fn read(ctx: Context, input: Read) -> Output<MailDetail> {
    ctx.run_mail_read(|client, epoch| async move {
        client
            .mail_detail(
                epoch,
                &input.target,
                input.auto_fetch_limit,
                input.allow_large,
            )
            .await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Reply {
    #[serde(flatten)]
    #[schemars(with = "Target")]
    target: MailTarget,
    /// 生成回复全部收件人的模板。
    #[serde(default)]
    reply_all: bool,
}
async fn reply_template(ctx: Context, input: Reply) -> Output<MailReplyTemplate> {
    ctx.run_mail_read(|client, epoch| async move {
        client
            .mail_reply_template(epoch, &input.target, input.reply_all)
            .await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Download {
    #[serde(flatten)]
    #[schemars(with = "Target")]
    target: MailTarget,
    /// 取邮件详情附件的 `index`。
    index: u32,
    /// 本机新文件路径。
    output_path: String,
}
#[derive(Serialize, JsonSchema)]
struct Downloaded {
    path: String,
    bytes: u64,
}
async fn download(ctx: Context, input: Download) -> Output<Downloaded> {
    let path = Path::new(&input.output_path);
    ctx.run_mail_read(|client, epoch| async move {
        client
            .mail_download_attachment(epoch, &input.target, input.index, path)
            .await
    })
    .await?;
    let bytes = tokio::fs::metadata(path)
        .await
        .map_err(|_| OpError::internal("附件已保存，无法读取文件大小"))?
        .len();
    Ok(OpSuccess::new(Downloaded {
        path: input.output_path,
        bytes,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Seen {
    #[serde(flatten)]
    #[schemars(with = "Target")]
    target: MailTarget,
    /// `true` 标为已读，`false` 标为未读。
    seen: bool,
}
async fn mark_seen(ctx: Context, input: Seen) -> Output<()> {
    ctx.run_mail_write(|client, epoch| async move {
        client.mail_set_seen(epoch, &input.target, input.seen).await
    })
    .await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Flagged {
    #[serde(flatten)]
    #[schemars(with = "Target")]
    target: MailTarget,
    /// `true` 添加星标，`false` 取消。
    flagged: bool,
}
async fn mark_flagged(ctx: Context, input: Flagged) -> Output<()> {
    ctx.run_mail_write(|client, epoch| async move {
        client
            .mail_set_flagged(epoch, &input.target, input.flagged)
            .await
    })
    .await
}

async fn trash(ctx: Context, input: Target) -> Output<MailTrashOutcome> {
    ctx.run_mail_write(|client, epoch| async move {
        client.mail_move_to_trash(epoch, &input.into()).await
    })
    .await
    .map(trash_result)
}

fn trash_result(mut result: OpSuccess<MailTrashOutcome>) -> OpSuccess<MailTrashOutcome> {
    result.partial_error = match result.data.status {
        MailTrashStatus::Moved => None,
        MailTrashStatus::FailedBeforeCopy => Some(
            UbaaError::new(
                ErrorCode::BusinessRejected,
                ErrorKind::Upstream,
                false,
                "邮件复制到已删除文件夹前失败",
            )
            .into(),
        ),
        MailTrashStatus::PartialOrUnknown => {
            Some(UbaaError::outcome_unknown("邮件移动结果不确定，请先核对两个文件夹").into())
        }
    };
    result
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Attachment {
    /// 收件人看到的附件名。
    filename: String,
    /// 附件 MIME 类型。
    content_type: Option<String>,
    /// 本机附件路径。
    path: String,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Compose {
    /// 使用已绑定地址或已验证的别名。
    from: Option<String>,
    /// 发件人显示名称。
    from_name: Option<String>,
    /// 收件地址列表，回复时先核对回复模板。
    to: Vec<String>,
    /// 抄送地址列表。
    #[serde(default)]
    cc: Vec<String>,
    /// 邮件主题。
    subject: String,
    /// 邮件正文。
    body: String,
    /// 回复时取原邮件的完整 `target`。
    reply_to_target: Option<Target>,
    /// 回复全部收件人。
    #[serde(default)]
    reply_all: bool,
    /// 将随邮件上传的本机附件。
    #[serde(default)]
    attachments: Vec<Attachment>,
}

impl From<Compose> for MailComposeRequest {
    fn from(input: Compose) -> Self {
        Self {
            from: input.from,
            from_name: input.from_name,
            to: input.to,
            cc: input.cc,
            subject: input.subject,
            body: input.body,
            reply_to_target: input.reply_to_target.map(Into::into),
            reply_all: input.reply_all,
            attachments: input
                .attachments
                .into_iter()
                .map(|a| MailComposeAttachment {
                    filename: a.filename,
                    content_type: a.content_type,
                    path: a.path,
                })
                .collect(),
        }
    }
}

async fn draft(ctx: Context, input: Compose) -> Output<MailDraftSaved> {
    ctx.run_mail_write(
        |client, epoch| async move { client.mail_save_draft(epoch, &input.into()).await },
    )
    .await
}

async fn send(ctx: Context, input: Compose) -> Output<MailSendOutcome> {
    ctx.run_mail_write(|client, epoch| async move { client.mail_send(epoch, &input.into()).await })
        .await
        .map(send_result)
}

fn send_result(mut result: OpSuccess<MailSendOutcome>) -> OpSuccess<MailSendOutcome> {
    if result.data.status == MailSendStatus::OutcomeUnknown {
        result.partial_error =
            Some(UbaaError::outcome_unknown("邮件投递结果未知，请先核对").into());
    }
    result
}

#[cfg(test)]
mod tests {
    use super::{Download, Page};
    use crate::ops::{OpSuccess, find_by_id};
    use serde_json::json;
    use ubaa_core::facade::{MailSendOutcome, MailSendStatus};

    #[test]
    fn 列表默认读取收件箱而搜索必须提供关键词() {
        let page: Page<Option<String>> = serde_json::from_value(json!({})).unwrap();
        assert_eq!(page.folder, "INBOX");
        assert_eq!(page.limit, 20);
        assert!(page.before_uid.is_none() && page.keyword.is_none());
        assert!(serde_json::from_value::<Page<String>>(json!({})).is_err());
        for (id, optional) in [("mail.list", true), ("mail.search", false)] {
            let schema = (find_by_id(id).unwrap().input_schema)();
            let validator = jsonschema::validator_for(&schema).unwrap();
            assert_eq!(validator.is_valid(&json!({})), optional);
            assert!(validator.is_valid(&json!({"keyword":"通知","before_uid":7})));
        }
    }

    #[test]
    fn 附件下载要求完整目标且拒绝未知字段() {
        let schema = (find_by_id("mail.attachment.download").unwrap().input_schema)();
        let validator = jsonschema::validator_for(&schema).unwrap();
        let mut args = json!({"folder":"INBOX", "uid":9, "index":0, "output_path":"fixture"});
        assert!(!validator.is_valid(&args));
        args["uid_validity"] = json!(12);
        assert!(validator.is_valid(&args));
        assert!(serde_json::from_value::<Download>(args.clone()).is_ok());
        args["extra"] = json!(1);
        assert!(!validator.is_valid(&args));
        assert!(serde_json::from_value::<Download>(args).is_err());
    }

    #[test]
    fn 发信结果架构保留副本和投递的不确定状态() {
        let op = find_by_id("mail.send").unwrap();
        let validator = jsonschema::validator_for(&(op.output_schema)()).unwrap();
        for status in [
            MailSendStatus::Sent,
            MailSendStatus::SentWithoutSavedCopy,
            MailSendStatus::SentCopyUncertain,
            MailSendStatus::OutcomeUnknown,
        ] {
            let result = super::send_result(OpSuccess::new(MailSendOutcome {
                status,
                message_id: "fixture".into(),
            }));
            let value = json!(result);
            assert!(validator.is_valid(&value));
            assert_eq!(value["data"]["message_id"], "fixture");
            assert_eq!(value["data"]["status"], json!(status));
            assert_eq!(
                result.partial_error.is_some(),
                status == MailSendStatus::OutcomeUnknown
            );
            if let Some(e) = result.partial_error {
                assert!(e.outcome_unknown && !e.retryable);
                assert_eq!(e.exit_code, 5);
            }
        }
    }

    #[test]
    fn 移除邮件保留状态并区分复制前失败和未知结果() {
        use super::{MailTrashOutcome, MailTrashStatus};
        for (status, exit) in [
            (MailTrashStatus::FailedBeforeCopy, 6),
            (MailTrashStatus::PartialOrUnknown, 5),
        ] {
            let result = super::trash_result(OpSuccess::new(MailTrashOutcome { status }));
            assert_eq!(result.data.status, status);
            let e = result.partial_error.unwrap();
            assert_eq!(e.exit_code, exit);
            assert_eq!(e.outcome_unknown, exit == 5);
            assert!(!e.retryable);
        }
    }
}
