use super::Receipt;
use crate::agent::protocol::UiCard;
use std::sync::atomic::{AtomicU64, Ordering};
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

pub enum AgentTurnInput {
    UserMessage { text: String, images: Vec<Vec<u8>> },
}

impl AgentTurnInput {
    pub(crate) fn history_prompt(&self) -> String {
        match self {
            Self::UserMessage { text, images } if !images.is_empty() => {
                format!("{text}\n[附 {} 张图片]", images.len())
                    .trim()
                    .to_owned()
            }
            Self::UserMessage { text, .. } => text.clone(),
        }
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

#[derive(Clone, Debug)]
pub struct Confirmation {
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
    pub campus: Option<Box<ubaa_tools::backend::PreparedWrite>>,
    pub canonical_object_key: String,
    pub effect_key: String,
    pub route: String,
    pub confirmation: Confirmation,
    pub form_approved: Option<bool>,
}

pub enum WriteOutcome {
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
