use super::{Receipt, WorkspaceFile};
use crate::agent::protocol::UiCard;
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};
use ubaa_core::facade::AccountFence;

pub(super) fn unique() -> u64 {
    static NEXT: AtomicU64 = AtomicU64::new(1);
    NEXT.fetch_add(1, Ordering::Relaxed)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ExecutionMode {
    ReadOnly,
    Mutating,
}

#[derive(Clone)]
pub struct AgentBinding {
    pub campus: crate::agent::tools::Campus,
    pub academic: crate::agent::tools::Academic,
    pub account_id: String,
    pub auth_generation: u64,
    pub recipient_id: String,
    pub session_id: String,
    pub backend: Option<std::sync::Arc<ubaa_tools::backend::CampusBackend>>,
    pub memories: Option<crate::PersonalMemories>,
    pub guard: Option<AccountFence>,
}

impl AgentBinding {
    pub(crate) fn mail_status(
        &self,
    ) -> Result<ubaa_core::facade::MailBindingStatus, crate::agent::protocol::ToolError> {
        use crate::agent::protocol::ToolError;
        let status = self
            .backend
            .as_ref()
            .ok_or_else(ToolError::unavailable)?
            .mail_binding_status(&self.account_id, self.auth_generation)
            .map_err(super::read_error)?;
        if !status.bound {
            return Err(ToolError::stale());
        }
        Ok(status)
    }
    pub(crate) fn check_mail(&self, epoch: i64) -> Result<(), crate::agent::protocol::ToolError> {
        if self.mail_status()?.binding_epoch != epoch {
            return Err(crate::agent::protocol::ToolError::stale());
        }
        Ok(())
    }

    pub(crate) fn with_memories<Output>(
        &self,
        operation: impl FnOnce(&crate::PersonalMemories) -> Result<Output, crate::AiError>,
    ) -> Result<Output, crate::AiError> {
        let memories = self.memories.as_ref().ok_or(crate::AiError::Unavailable)?;
        if let Some(guard) = &self.guard {
            guard
                .with_current(|| operation(memories))
                .map_err(|_| crate::AiError::Cancelled)?
        } else {
            operation(memories)
        }
    }

    pub(super) fn valid(&self) -> bool {
        !self.account_id.trim().is_empty()
            && !self.recipient_id.trim().is_empty()
            && !self.session_id.trim().is_empty()
            && self.auth_generation > 0
            && self.guard.as_ref().is_none_or(|guard| {
                guard.matches_generation(self.auth_generation) && guard.check().is_ok()
            })
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct AgentUsage {
    pub rounds: usize,
    pub tools: usize,
    pub requests: usize,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub struct InteractionTicket {
    pub turn_id: u64,
    pub ticket_id: u64,
    pub auth_generation: u64,
}

pub enum InteractiveRequest {
    Question {
        question: String,
        options: Vec<String>,
        allow_custom: bool,
    },
    Venue {
        space: Box<ubaa_tools::backend::Space>,
        conflicts: Vec<String>,
    },
    HangzhouCancel(Box<ubaa_tools::backend::Space>),
    Exercise,
    Scan,
}
pub enum InteractiveInput {
    Answer(String),
    Booking(Box<ubaa_tools::backend::BookingInput>),
    Exercise(std::sync::Arc<ubaa_tools::backend::ExerciseInput>),
    Scan(std::sync::Arc<ubaa_tools::backend::ScanInput>),
}
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum AppActionRequest {
    Execute,
    OpenPage {
        page: String,
    },
    UpdateSetting {
        setting: String,
        value: String,
    },
    ExportIcs {
        from: Option<String>,
        through: Option<String>,
        include_completed: Option<bool>,
    },
    OpenLiveOrReplay {
        name: String,
        session: Option<String>,
        value: String,
    },
}

pub enum AppActionResult {
    Prepared(String),
    Verified,
    Rejected,
    Unknown,
}

pub struct LocalFileInput {
    pub path: std::path::PathBuf,
    pub name: String,
}
pub enum AgentTurnInput {
    UserMessage {
        text: String,
        images: Vec<Vec<u8>>,
        files: Vec<LocalFileInput>,
    },
}

impl AgentTurnInput {
    pub(crate) fn history_prompt(&self) -> String {
        use std::fmt::Write;
        let Self::UserMessage {
            text,
            images,
            files,
        } = self;
        if images.is_empty() && files.is_empty() {
            return text.clone();
        }
        let mut prompt = text.clone();
        if !images.is_empty() {
            let _ = write!(prompt, "\n[附 {} 张图片]", images.len());
        }
        if !files.is_empty() {
            let names = files
                .iter()
                .map(|f| f.name.as_str())
                .collect::<Vec<_>>()
                .join(", ");
            let _ = write!(prompt, "\n[附 {} 个文件：{names}]", files.len());
        }
        prompt.trim().to_owned()
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum DataScope {
    Agenda,
    Memory,
    SchoolCache,
}

pub enum AgentEvent {
    DataChanged(Vec<DataScope>),
    Progress(String),
    ToolStep(super::ToolStep),
    Card(UiCard),
    Need(InteractionTicket, AgentNeed),
    ReasoningDelta(String),
    TextDelta(String),
    TextReset,
    WebSearchDisabled,
    Finished(Result<AgentUsage, crate::AiError>),
}

pub enum AgentNeed {
    Confirm(Vec<Confirmation>),
    InteractiveInput(InteractiveRequest),
    AppAction(AppActionRequest),
    Reauth,
}

impl AgentNeed {
    pub(super) fn accepts(&self) -> fn(&AgentReply) -> bool {
        match self {
            Self::Confirm(_) => |reply| matches!(reply, AgentReply::Confirm(_)),
            Self::InteractiveInput(_) => |reply| matches!(reply, AgentReply::InteractiveInput(_)),
            Self::AppAction(_) => |reply| matches!(reply, AgentReply::AppAction(_)),
            Self::Reauth => |reply| matches!(reply, AgentReply::Reauth(_)),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConfirmationAgenda {
    pub action: String,
    pub is_task: bool,
    pub title: String,
    pub start: Option<String>,
    pub end: Option<String>,
    pub all_day: bool,
    pub course_name: Option<String>,
    pub note: Option<String>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FileWriteKind {
    UploadBhpan,
    SubmitSpoc,
    CloudPrint,
}
#[derive(Clone, Debug)]
pub struct ConfirmationFileWrite {
    pub kind: FileWriteKind,
    pub needs_local_file: bool,
    pub source_name: Option<String>,
    pub source_origin: Option<String>,
    pub source_size: Option<u64>,
    pub resolved_name: Option<String>,
    pub deadline: Option<String>,
    pub allowed_extensions: Vec<String>,
    pub existing_submission: Option<String>,
    pub course_name: Option<String>,
    pub assignment_title: Option<String>,
}
/// 仅供本机确认与写信页预填。附件路径来自工作区，不能写入模型回执或日志。
#[derive(Clone)]
pub struct MailComposeDraft {
    pub sender: String,
    pub binding_epoch: i64,
    pub send: bool,
    pub request: ubaa_core::facade::MailComposeRequest,
}
impl MailComposeDraft {
    pub(super) fn preview(&self) -> String {
        let mail = &self.request;
        let attachments = mail
            .attachments
            .iter()
            .map(|a| a.filename.as_str())
            .collect::<Vec<_>>()
            .join("、");
        format!(
            "发件人：{}\n收件人：{}\n抄送：{}\n主题：{}\n附件：{}\n正文：\n{}",
            self.sender,
            mail.to.join("、"),
            mail.cc.join("、"),
            mail.subject,
            attachments,
            mail.body
        )
    }
}

impl std::fmt::Debug for MailComposeDraft {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MailComposeDraft")
            .field("send", &self.send)
            .finish_non_exhaustive()
    }
}

#[derive(Clone, Debug)]
pub struct Confirmation {
    pub mail: Option<Box<MailComposeDraft>>,
    pub file_write: Option<ConfirmationFileWrite>,
    pub action_label: String,
    pub target: String,
    pub conflicts: Vec<String>,
    pub consequence: String,
    pub tool: String,
    pub is_local: bool,
    pub agenda: Option<ConfirmationAgenda>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct ConfirmationEdit {
    pub local_file_path: Option<String>,
    pub local_file_name: Option<String>,
    pub index: usize,
    pub title: Option<String>,
    pub start: Option<String>,
    pub end: Option<String>,
    pub all_day: Option<bool>,
    pub clear_course: bool,
    pub note: Option<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ConfirmDecision {
    pub approved: bool,
    pub selected_indices: Option<Vec<usize>>,
    pub edits: Vec<ConfirmationEdit>,
}

impl ConfirmDecision {
    #[must_use]
    pub const fn accept_all() -> Self {
        Self {
            approved: true,
            selected_indices: None,
            edits: Vec::new(),
        }
    }

    #[must_use]
    pub const fn decline() -> Self {
        Self {
            approved: false,
            selected_indices: None,
            edits: Vec::new(),
        }
    }
}

#[derive(Clone)]
pub struct PreparedAction {
    pub(crate) file_pins: Vec<Arc<super::workspace::CachedFile>>,
    pub(crate) file_source: Option<Arc<WorkspaceFile>>,
    pub campus: Option<Box<ubaa_tools::backend::PreparedWrite>>,
    pub canonical_object_key: String,
    pub effect_key: String,
    pub route: String,
    pub confirmation: Confirmation,
    pub form_approved: Option<bool>,
}

pub enum WriteOutcome {
    MailSend(ubaa_core::facade::MailSendStatus),
    MailDraftSaved,
    Verified(Receipt),
    PendingApproval(Option<Receipt>),
    Rejected(String),
    Unknown(String),
    Unverified(Receipt),
}

pub enum AgentReply {
    Confirm(ConfirmDecision),
    InteractiveInput(Option<InteractiveInput>),
    AppAction(AppActionResult),

    Reauth(AgentBinding),
}

impl AgentReply {
    #[must_use]
    pub const fn confirm(approved: bool) -> Self {
        Self::Confirm(if approved {
            ConfirmDecision::accept_all()
        } else {
            ConfirmDecision::decline()
        })
    }
}
