use super::super::{BridgeAiFailure, probe::BridgeAiProviderOptions};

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
    ToolStep,
    Progress,
    Card,
    Need,
    TextDelta,
    TextReset,
    Finished,
}
pub struct BridgeAgentEvent {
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
    HostInput,
    HostCall,
    Reauth,
}
pub struct BridgeAgentNeed {
    pub ticket: BridgeAgentTicket,
    pub kind: BridgeAgentNeedKind,
    pub confirmations: Vec<BridgeAgentConfirmation>,
    pub input: Option<String>,
    pub call: Option<BridgeAgentHostCall>,
}
pub enum BridgeAgentHostKind {
    AppAction,
    Prepare,
    Submit,
}
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeAgentMemoryAction {
    Save,
    Update,
    Delete,
}
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeAgentMemoryKind {
    Preference,
    Goal,
    LearningExperience,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct BridgeMemoryChange {
    pub action: BridgeAgentMemoryAction,
    pub id: Option<String>,
    pub version: Option<String>,
    pub kind: Option<BridgeAgentMemoryKind>,
    pub topic: Option<String>,
    pub text: Option<String>,
}
#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeAgentAgendaAction {
    Create,
    Update,
    Delete,
    SetCompletion,
    SetOverlay,
    ClearOverlay,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct BridgeAgentAgenda {
    pub all_day: Option<bool>,
    pub rrule: Option<String>,
    pub scope: Option<String>,
    pub occurrence_start: Option<String>,
    pub school_source: Option<String>,
    pub hidden: Option<bool>,
    pub note: Option<String>,
    pub action: BridgeAgentAgendaAction,
    pub id: Option<String>,
    pub title: Option<String>,
    pub start: Option<String>,
    pub end: Option<String>,
    pub completed: Option<bool>,
}
pub struct BridgeAgentHostCall {
    pub academic: Option<super::academic::BridgeAcademicRequest>,
    pub files: Option<super::files::BridgeFilesRequest>,
    pub exercise: Option<super::exercise::BridgeExerciseRequest>,
    pub app: Option<super::app::BridgeAppRequest>,
    pub campus_request: Option<BridgeCampusRequest>,
    pub agenda_batch: Option<Vec<BridgeAgentAgenda>>,
    pub memory: Option<BridgeMemoryChange>,
    pub kind: BridgeAgentHostKind,
    pub agenda: Option<BridgeAgentAgenda>,
    pub host_resource_token: Option<String>,
}

pub struct BridgePreparedMemory {
    pub memory: BridgeMemoryChange,
    pub confirmation: BridgeAgentConfirmation,
    pub host_resource_token: String,
}
pub struct BridgeAgentPrepared {
    pub agenda: BridgeAgentAgenda,
    pub confirmation: BridgeAgentConfirmation,
    pub host_resource_token: String,
}
pub struct BridgeAgentReceipt {
    pub school_source: Option<String>,
    pub title: Option<String>,
    pub occurrence_start: Option<String>,
    pub agenda_id: String,
    pub start: Option<String>,
    pub end: Option<String>,
}
pub enum BridgeWriteOutcomeKind {
    Verified,
    PendingApproval,
    Rejected,
    Unknown,
}
pub struct BridgeWriteOutcome {
    pub exercise_record_id: Option<i32>,
    pub moved: Option<super::files::BridgeMoveReceipt>,
    pub app_action: Option<super::app::BridgeAppAction>,
    pub action_key: Option<String>,
    pub campus_receipt: Option<BridgeCampusReceipt>,
    pub memory_id: Option<String>,
    pub kind: BridgeWriteOutcomeKind,
    pub receipt: Option<BridgeAgentReceipt>,
    pub reason: Option<String>,
}
#[derive(Clone, Copy)]
pub enum BridgeAgentHostError {
    Unavailable,
    AuthRequired,
    StaleRef,
    Ineligible,
    Unsupported,
}
pub enum BridgeAgentReplyKind {
    Confirm,
    HostInput,
    AppAction,
    Prepared,
    Submitted,
    Reauth,
}
pub struct BridgeAgentReply {
    pub order_check: Option<super::snapshot::BridgeOrderCheck>,
    pub action_prepared: Option<BridgeActionPrepared>,
    pub renewal_baseline: Option<BridgeAgentLoan>,
    pub loans: Option<Vec<BridgeAgentLoan>>,
    pub campus_prepared: Option<BridgeCampusPrepared>,
    pub prepared_batch: Option<Vec<BridgeAgentPrepared>>,
    pub prepared_memory: Option<BridgePreparedMemory>,
    pub kind: BridgeAgentReplyKind,
    pub approved: Option<bool>,
    pub host_resource_token: Option<String>,
    pub prepared: Option<BridgeAgentPrepared>,
    pub outcome: Option<BridgeWriteOutcome>,
    pub error: Option<BridgeAgentHostError>,
}

#[derive(serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeCampusOperation {
    Renew,
    Reserve,
    Cancel,
}
#[derive(serde::Serialize, serde::Deserialize)]
pub struct BridgeAgentLoan {
    pub id: String,
    pub title: String,
    pub loan_date: Option<String>,
    pub due_date: Option<String>,
    pub renew_times: Option<u32>,
    pub remaining: Option<u32>,
    pub overdue: Option<bool>,
    pub route: String,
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
#[derive(serde::Serialize, serde::Deserialize)]
pub struct BridgeCampusRequest {
    pub kind: BridgeCampusOperation,
    pub loan: Option<BridgeAgentLoan>,
    pub space: Option<BridgeAgentSpace>,
}
pub struct BridgeCampusPrepared {
    pub request: BridgeCampusRequest,
    pub host_resource_token: String,
    pub confirmation: BridgeAgentConfirmation,
}
pub struct BridgeCampusReceipt {
    pub id: String,
    pub start: Option<String>,
    pub end: Option<String>,
    pub date: Option<String>,
}

pub struct BridgeActionPrepared {
    pub signin: Option<super::academic::BridgeAcademicTarget>,
    pub key: String,
    pub effect: String,
    pub route: String,
    pub confirmation: BridgeAgentConfirmation,
    pub host_resource_token: String,
    pub exercise: Option<super::exercise::BridgeExerciseRequest>,
}
