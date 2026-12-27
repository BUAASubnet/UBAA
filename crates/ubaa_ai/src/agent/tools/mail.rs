use super::{coverage, detail::chunk, invalid_arg, parse, plan};
use crate::agent::{
    protocol::{RefId, ToolError, ToolOutput, ToolProjection, UntrustedContent},
    runtime::{
        CallPlan, ExecutionMode, FileSource, Invocation, LocalObject, MailComposeDraft,
        OpaqueLocal, PreparedAction, RefKind, RefRecord, ToolFuture, ToolHandler, ToolRegistry,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_core::facade::{MailComposeRequest, MailQuery, MailTarget};
use ubaa_tools::backend::{CampusFacts, CampusWrite, MailWriteChange, ReadQuery};

pub(crate) fn register(registry: &mut ToolRegistry, epoch: i64) {
    registry.register(List(epoch));
    registry.register(Compose(epoch));
}

struct List(i64);

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Filter {
    folder: Option<String>,
    keyword: Option<String>,
    before_uid: Option<u32>,
    limit: Option<u32>,
}

impl ToolHandler for List {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "mail_list".try_into().unwrap(),
            "按 UID 降序查校园邮件，folder 默认 INBOX，keyword 在服务器检索。用 next_before_uid 翻页，用 ref 调用 item_detail 只读正文和附件。受学校邮箱服务器 IMAP 同步天数设置影响，较早邮件可能查不到，可在网页端查看。",
            json!({"type":"object","additionalProperties":false,"properties":{
                "folder":{"type":"string"},"keyword":{"type":"string"},
                "before_uid":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1,"maximum":50,"default":20}
            }}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let f: Filter = parse(&args)?;
        if matches!(f.limit, Some(0 | 51..)) || f.before_uid == Some(0) {
            return Err(invalid_arg("limit 应为 1 到 50，before_uid 应为正整数"));
        }
        Ok(plan(args, vec![], "查询校园邮件"))
    }
    fn read<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, ToolProjection> {
        Box::pin(async move {
            let f: Filter = parse(&call.arguments)?;
            let status = call.context.binding()?.mail_status()?;
            if status.binding_epoch != self.0 {
                return Err(ToolError::stale());
            }
            let query = MailQuery {
                folder: f.folder.unwrap_or_else(|| "INBOX".into()),
                keyword: f.keyword,
                before_uid: f.before_uid,
                limit: f.limit.unwrap_or(20),
            };
            let CampusFacts::MailList {
                binding_epoch,
                page,
            } = call
                .context
                .campus_facts(ReadQuery::MailList(query))
                .await?
            else {
                return Err(ToolError::unavailable());
            };
            if binding_epoch != self.0 {
                return Err(ToolError::stale());
            }
            let mut refs = vec![];
            let mut items = vec![];
            for mail in page.items {
                let target = mail.target;
                let uid = target.uid;
                let record = RefRecord::new(
                    RefKind::Object("mail".into()),
                    json!(["mail", binding_epoch, target]).to_string(),
                    OpaqueLocal::Object(LocalObject::Mail {
                        target,
                        binding_epoch,
                    }),
                );
                let from: Vec<_> = mail
                    .from
                    .into_iter()
                    .map(|a| json!({"name":a.name.map(UntrustedContent::new),"address":a.address}))
                    .collect();
                items.push(json!({"ref":record.ref_id,"uid":uid,"subject":UntrustedContent::new(mail.subject),
                    "from":from,"date_unix_secs":mail.date_unix_secs,"seen":mail.seen,"flagged":mail.flagged,
                    "has_attachments":mail.has_attachments,"size_bytes":mail.size_bytes}));
                refs.push(record);
            }
            let mut output = ToolOutput::ok(
                json!({"email":status.email,"aliases":status.aliases,"items":items,"folder_total_count":page.total_count,"folder_unread_count":page.unread_count,"next_before_uid":page.next_before_uid}),
            );
            output.coverage = Some(coverage(
                items.is_empty(),
                vec![],
                false,
                page.next_before_uid.is_some(),
            ));
            let mut projection = ToolProjection::new(output)?;
            projection.local_refs = refs;
            Ok(projection)
        })
    }
}

pub(super) async fn detail(
    call: &Invocation<'_>,
    target: &MailTarget,
    binding_epoch: i64,
    offset: usize,
) -> Result<ToolProjection, ToolError> {
    call.context.binding()?.check_mail(binding_epoch)?;
    let query = ReadQuery::MailDetail {
        target: target.clone(),
        binding_epoch: Some(binding_epoch),
        allow_large: false,
    };
    let CampusFacts::MailDetail(mail) = call.context.campus_facts(query).await? else {
        return Err(ToolError::unavailable());
    };
    if mail.truncated_due_to_size {
        let mut output = ToolOutput::ok(
            json!({"truncated_due_to_size":true,"size_bytes":mail.raw_size_bytes,"notice":"邮件超过 10 MiB，请在校园邮箱页按需加载"}),
        );
        output.coverage = Some(coverage(false, vec!["正文与附件".into()], false, false));
        return ToolProjection::new(output);
    }
    let mut result = chunk(&mail.plain_text, offset, &[], false)?;
    if offset > 0 {
        return Ok(result);
    }
    let mut files = vec![];
    for file in mail.attachments.into_iter().filter(|f| !f.is_inline) {
        let record = call
            .context
            .register_attachment(FileSource::MailAttachment {
                target: target.clone(),
                binding_epoch,
                attachment_index: file.index,
                filename: file.filename.clone(),
                content_type: file.content_type,
                size_bytes: file.size_bytes,
            })?;
        files.push(json!({"ref_id":record.ref_id,"name":UntrustedContent::new(file.filename),"size_bytes":file.size_bytes}));
        result.local_refs.push(record);
    }
    if !files.is_empty() {
        if let Some(data) = &mut result.model_view.data {
            data["attachment_files"] = json!(files);
        }
        if mail.plain_text.is_empty() {
            result.model_view.coverage = Some(coverage(false, vec![], false, false));
        }
    }
    Ok(result)
}

struct Compose(i64);

#[derive(Deserialize, PartialEq)]
#[serde(rename_all = "snake_case")]
enum Mode {
    Send,
    Draft,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Message {
    mode: Mode,
    from: Option<String>,
    to: Vec<String>,
    cc: Option<Vec<String>>,
    subject: String,
    body: String,
    reply_to_ref: Option<RefId>,
    reply_all: Option<bool>,
    attachment_refs: Option<Vec<RefId>>,
}

impl ToolHandler for Compose {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "mail_compose".try_into().unwrap(),
            "发送邮件或保存草稿，须用户确认。回复时用 mail_list 的 ref，空 to、空主题和省略的 cc 沿用回复模板。附件用本地文件或已通过 files_read 读取的文件引用。仅在用户明确要求发送时用 send。",
            json!({"type":"object","additionalProperties":false,"required":["mode","to","subject","body"],"properties":{
                "from":{"type":"string","description":"可选发件邮箱，须为 mail_list 返回的主邮箱 email 或已验证别名 aliases。不填默认主邮箱，回复时优先沿用原邮件的收信地址。"},
                "mode":{"type":"string","enum":["send","draft"]},"to":{"type":"array","items":{"type":"string"}},
                "cc":{"type":"array","items":{"type":"string"}},"subject":{"type":"string"},"body":{"type":"string"},
                "reply_to_ref":{"type":"string"},"reply_all":{"type":"boolean"},"attachment_refs":{"type":"array","items":{"type":"string"}}
            }}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let msg: Message = parse(&args)?;
        if msg.reply_all == Some(true) && msg.reply_to_ref.is_none() {
            return Err(invalid_arg("回复全部需要原邮件引用"));
        }
        let refs = msg
            .reply_to_ref
            .into_iter()
            .chain(msg.attachment_refs.unwrap_or_default())
            .collect();
        let mut result = plan(args, refs, "预览邮件");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn preflight<'a>(
        &'a self,
        ctx: &'a crate::agent::runtime::TurnContext,
        _action: &'a PreparedAction,
    ) -> ToolFuture<'a, ()> {
        Box::pin(async move { ctx.binding()?.check_mail(self.0) })
    }
    fn prepare<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, Vec<PreparedAction>> {
        Box::pin(async move {
            let msg: Message = parse(&call.arguments)?;
            let status = call.context.binding()?.mail_status()?;
            let binding_epoch = self.0;
            if status.binding_epoch != binding_epoch {
                return Err(ToolError::stale());
            }
            let primary = status.email.as_deref().ok_or_else(ToolError::stale)?;
            let mut records = call.records.iter();
            let mut cc = msg.cc;
            let mut request = MailComposeRequest {
                from: msg.from.filter(|s| !s.is_empty()),
                to: msg.to,
                subject: msg.subject,
                body: msg.body,
                reply_all: msg.reply_all.unwrap_or(false),
                ..Default::default()
            };
            if msg.reply_to_ref.is_some() {
                let Some(OpaqueLocal::Object(LocalObject::Mail {
                    target,
                    binding_epoch: epoch,
                })) = records.next().map(|r| &r.local_payload)
                else {
                    return Err(invalid_arg("请选择原邮件"));
                };
                if *epoch != binding_epoch {
                    return Err(ToolError::stale());
                }
                let query = ReadQuery::MailReplyTemplate {
                    target: target.clone(),
                    binding_epoch: Some(*epoch),
                    reply_all: request.reply_all,
                };
                let CampusFacts::MailReplyTemplate(template) =
                    call.context.campus_facts(query).await?
                else {
                    return Err(ToolError::unavailable());
                };
                request.reply_to_target = Some(target.clone());
                request.from = request.from.or(template.suggested_from);
                if request.to.is_empty() {
                    request.to = template.to;
                }
                if request.subject.is_empty() {
                    request.subject = template.subject;
                }
                cc = cc.or(Some(template.cc));
            }
            let sender = status
                .sender(request.from.as_deref().unwrap_or(primary))
                .ok_or_else(|| {
                    invalid_arg("发件邮箱不在已验证地址列表中，请用 mail_list 查看主邮箱和别名")
                })?
                .to_owned();
            request.from = Some(sender.clone());
            request.cc = cc.unwrap_or_default();
            let send = msg.mode == Mode::Send;
            if send && request.to.is_empty() && request.cc.is_empty() {
                return Err(invalid_arg("发送邮件需要收件人"));
            }
            let mut pins = vec![];
            for record in records {
                let (file, pin) = call.context.compose_attachment(record).await?;
                request.attachments.push(file);
                pins.push(pin);
            }
            let draft = MailComposeDraft {
                sender,
                binding_epoch,
                send,
                request: request.clone(),
            };
            let change = if send {
                MailWriteChange::Send {
                    binding_epoch,
                    request,
                }
            } else {
                MailWriteChange::SaveDraft {
                    binding_epoch,
                    request,
                }
            };
            let mut action = call
                .context
                .prepare_campus(CampusWrite::Mail(Box::new(change)))
                .await?;
            action.file_pins = pins;
            action.confirmation.mail = Some(Box::new(draft));
            action.canonical_object_key = format!("mail:{binding_epoch}");
            action.effect_key = call.arguments.to_string();
            Ok(vec![action])
        })
    }
}
