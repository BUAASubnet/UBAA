use super::super::{BridgeAiFailure, probe::BridgeAiProviderOptions};

pub enum BridgeAgentTurnKind {
    UserMessage,
    CommitDraft,
    ImportNotice,
}
pub struct BridgeAgentTurnInput {
    pub images: Option<Vec<Vec<u8>>>,
    pub kind: BridgeAgentTurnKind,
    pub text: Option<String>,
    pub notice: Option<String>,
    pub draft_ref: Option<String>,
    pub selected_item_refs: Option<Vec<String>>,
}
pub enum BridgeDataScope {
    Agenda,
    Memory,
    SchoolCache,
}

pub enum BridgeAgentAcademic {
    Unknown,
    Undergraduate,
    Graduate,
}
pub enum BridgeAgentCampus {
    Beijing,
    Hangzhou,
    Unknown,
}
pub struct BridgeAgentAccess {
    pub account_id: String,
    pub auth_generation: u64,
    pub route: Option<crate::api::client::BridgeConnectionMode>,
    pub offline: bool,
}
pub struct BridgeAgentConfig {
    pub route: Option<crate::api::client::BridgeConnectionMode>,
    pub offline: Option<bool>,
    pub app_actions: Option<bool>,
    pub memory_enabled: bool,
    pub campus: BridgeAgentCampus,
    pub academic: Option<BridgeAgentAcademic>,
    pub account_id: String,
    pub auth_generation: u64,
    pub session_id: String,
    pub base_url: String,
    pub model: String,
    pub api_key: String,
    pub options: Option<BridgeAiProviderOptions>,
}
pub struct BridgeAgentHistoryExchange {
    pub prompt: String,
    pub answer: String,
}
pub struct BridgeAgentHistory {
    pub account_id: String,
    pub session_id: String,
    pub recipient_id: String,
    pub exchanges: Vec<BridgeAgentHistoryExchange>,
}
pub struct BridgeAgentLimits {
    pub max_rounds: u32,
    pub max_tools: u32,
    pub max_requests: u32,
}
pub struct BridgeAgentUsage {
    pub rounds: usize,
    pub tools: usize,
    pub requests: usize,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
}

pub enum BridgeAgentToolStepState {
    Running,
    Done,
    Failed,
}
pub struct BridgeAgentToolStep {
    pub step_id: u64,
    pub title: String,
    pub summary: Option<String>,
    pub state: BridgeAgentToolStepState,
    pub detail: Option<String>,
}
pub enum BridgeAgentEventKind {
    DataChanged,
    ToolStep,
    Progress,
    Card,
    Need,
    ReasoningDelta,
    TextDelta,
    TextReset,
    Finished,
}
pub struct BridgeAgentEvent {
    pub scopes: Option<Vec<BridgeDataScope>>,
    pub turn_id: u64,
    pub kind: BridgeAgentEventKind,
    pub text: Option<String>,
    pub tool_step: Option<BridgeAgentToolStep>,
    pub card: Option<BridgeAgentCard>,
    pub need: Option<BridgeAgentNeed>,
    pub usage: Option<BridgeAgentUsage>,
    pub failure: Option<BridgeAiFailure>,
}
pub enum BridgeAgentCardKind {
    Read,
    Draft,
    Receipt,
}
pub struct BridgeAgentDraftItem {
    pub all_day: bool,
    pub item_ref: String,
    pub conflicts: Vec<String>,
    pub title: String,
    pub start: String,
    pub end: String,
}
pub struct BridgeAgentCard {
    pub read: Option<super::super::history::BridgeAiHistoryCard>,
    pub kind: BridgeAgentCardKind,
    pub title: String,
    pub draft_ref: Option<String>,
    pub items: Vec<BridgeAgentDraftItem>,
    pub receipt: Option<BridgeAgentReceiptView>,
}
pub enum BridgeAgentWriteState {
    Declined,
    Succeeded,
    Failed,
    Uncertain,
}
pub struct BridgeAgentReceiptView {
    pub tool: String,
    pub operation: u64,
    pub target: String,
    pub state: BridgeAgentWriteState,
    pub receipt_ref: Option<String>,
    pub reason: Option<String>,
}

#[derive(Clone, Copy)]
pub struct BridgeAgentTicket {
    pub turn_id: u64,
    pub ticket_id: u64,
    pub auth_generation: u64,
}
pub struct BridgeAgentConfirmation {
    pub target: String,
    pub conflicts: Vec<String>,
    pub consequence: String,
}
pub enum BridgeAgentNeedKind {
    Confirm,
    InteractiveInput,
    AppAction,
    Reauth,
}
pub struct BridgeAgentNeed {
    pub ticket: BridgeAgentTicket,
    pub kind: BridgeAgentNeedKind,
    pub confirmations: Vec<BridgeAgentConfirmation>,
    pub input: Option<BridgeInteractiveRequest>,
    pub app: Option<super::app::BridgeAppRequest>,
}
pub enum BridgeInteractiveKind {
    Question,
    Venue,
    HangzhouCancel,
    Exercise,
    Scan,
}
pub struct BridgeInteractiveRequest {
    pub question: Option<String>,
    pub options: Vec<String>,
    pub allow_custom: bool,
    pub kind: BridgeInteractiveKind,
    pub space: Option<BridgeAgentSpace>,
    pub conflicts: Vec<String>,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct BridgeAgentSpace {
    pub provider: String,
    pub id: String,
    pub title: String,
    pub campus: String,
    pub building: String,
    pub start: String,
    pub end: String,
    pub route: String,
    pub eligible: bool,
    pub status: String,
    pub site: Option<String>,
    pub area: Option<String>,
    pub segment: Option<String>,
    pub page: Option<u32>,
}

pub enum BridgeAgentReplyKind {
    Confirm,
    InteractiveInput,
    AppAction,
}
pub enum BridgeAppResult {
    Prepared,
    Verified,
    Rejected,
    Unknown,
}
pub struct BridgeAgentReply {
    pub answer: Option<String>,
    pub kind: BridgeAgentReplyKind,
    pub approved: Option<bool>,
    pub result: Option<BridgeAppResult>,
    pub impact: Option<String>,
    pub beijing: Option<crate::api::write::BridgeCgyySubmitReservationRequest>,
    pub hangzhou: Option<crate::api::write::BridgeHangzhouCgyyReservationRequest>,
    pub reason: Option<String>,
    pub exercise: Option<crate::api::write::BridgeYgdkSubmitRequest>,
    pub qr: Option<String>,
    pub course_id: Option<String>,
    pub route: Option<crate::api::client::BridgeConnectionMode>,
}
