//! 校园邮箱的领域值。文件夹标识保留服务器返回的物理名。
use serde::{Deserialize, Serialize};

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum MailFolderKind {
    Inbox,
    Sent,
    Drafts,
    Trash,
    Junk,
    Custom,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailFolder {
    pub name: String,
    pub display_name: String,
    pub kind: MailFolderKind,
    pub unread_count: u32,
    pub total_count: u32,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailTarget {
    pub folder: String,
    pub uid_validity: u32,
    pub uid: u32,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailAddress {
    pub name: Option<String>,
    pub address: String,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailEnvelope {
    pub target: MailTarget,
    pub message_id: Option<String>,
    pub subject: String,
    pub from: Vec<MailAddress>,
    pub to: Vec<MailAddress>,
    pub date_unix_secs: Option<i64>,
    pub seen: bool,
    pub flagged: bool,
    pub has_attachments: bool,
    pub size_bytes: u32,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailInboxSnapshot {
    pub folder: String,
    pub uid_validity: u32,
    pub total_count: u32,
    pub unread_count: u32,
    pub items: Vec<MailEnvelope>,
    pub next_before_uid: Option<u32>,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailAttachmentMeta {
    pub index: u32,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: u32,
    pub content_id: Option<String>,
    pub is_inline: bool,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailInlineAsset {
    pub content_id: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailDetail {
    pub envelope: MailEnvelope,
    pub cc: Vec<MailAddress>,
    pub reply_to: Vec<MailAddress>,
    pub plain_text: String,
    pub text_body: Option<String>,
    pub html_body: Option<String>,
    pub inline_assets: Vec<MailInlineAsset>,
    pub attachments: Vec<MailAttachmentMeta>,
    pub truncated_due_to_size: bool,
    pub raw_size_bytes: u32,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailQuery {
    pub folder: String,
    pub before_uid: Option<u32>,
    pub limit: u32,
    pub keyword: Option<String>,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailComposeAttachment {
    pub filename: String,
    pub content_type: Option<String>,
    pub path: String,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailComposeRequest {
    #[serde(default)]
    pub from: Option<String>,
    #[serde(default)]
    pub from_name: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub subject: String,
    pub body: String,
    pub reply_to_target: Option<MailTarget>,
    pub reply_all: bool,
    pub attachments: Vec<MailComposeAttachment>,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailReplyTemplate {
    #[serde(default)]
    pub suggested_from: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub subject: String,
    pub in_reply_to: Option<String>,
    pub references: Vec<String>,
    pub quoted_header: String,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum MailSendStatus {
    Sent,
    SentWithoutSavedCopy,
    SentCopyUncertain,
    OutcomeUnknown,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailSendOutcome {
    pub status: MailSendStatus,
    pub message_id: String,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailDraftSaved {
    pub folder: String,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum MailTrashStatus {
    Moved,
    FailedBeforeCopy,
    PartialOrUnknown,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailTrashOutcome {
    pub status: MailTrashStatus,
}

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct MailBindingStatus {
    #[serde(default)]
    pub aliases: Vec<String>,
    pub bound: bool,
    pub email: Option<String>,
    pub binding_epoch: i64,
}
