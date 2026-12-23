use super::super::{BridgeAiFailure, probe::BridgeAiProviderOptions};

pub enum BridgeAgentTurnKind {
    UserMessage,
}
pub struct BridgeLocalFileInput {
    pub path: String,
    pub name: String,
}
pub struct BridgeAgentTurnInput {
    pub files: Option<Vec<BridgeLocalFileInput>>,
    pub images: Option<Vec<Vec<u8>>>,
    pub kind: BridgeAgentTurnKind,
    pub text: Option<String>,
    pub web_search: Option<bool>,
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
    pub auth_generation: i64,
    pub route: Option<crate::api::mirrors::ConnectionMode>,
    pub offline: bool,
}
pub struct BridgeAgentConfig {
    pub route: Option<crate::api::mirrors::ConnectionMode>,
    pub offline: Option<bool>,
    pub app_actions: Option<bool>,
    pub campus: BridgeAgentCampus,
    pub academic: Option<BridgeAgentAcademic>,
    pub account_id: String,
    pub auth_generation: i64,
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
pub struct BridgeAgentUsage {
    pub rounds: u32,
    pub tools: u32,
    pub requests: u32,
    pub input_tokens: Option<i64>,
    pub output_tokens: Option<i64>,
}

pub enum BridgeAgentToolStepState {
    Running,
    Done,
    Failed,
}
pub struct BridgeAgentToolStep {
    pub step_id: i64,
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
    pub turn_id: i64,
    pub kind: BridgeAgentEventKind,
    pub text: Option<String>,
    pub tool_step: Option<BridgeAgentToolStep>,
    pub card: Option<BridgeAgentCard>,
    pub need: Option<BridgeAgentNeed>,
    pub usage: Option<BridgeAgentUsage>,
    pub failure: Option<BridgeAiFailure>,
    pub provider_issue: Option<crate::api::mirrors::ProviderIssue>,
    pub http_status: Option<u16>,
}
pub struct BridgeFileDownloadReceipt {
    pub bytes: i64,
    pub batch: bool,
}

pub struct BridgeFileDeliveryItem {
    pub delivery_id: String,
    pub name: String,
    pub source_label: String,
    pub size_bytes: Option<i64>,
    pub size_text: Option<String>,
    pub is_folder: bool,
    pub can_batch_zip: bool,
}
pub struct BridgeFileDeliveryCard {
    pub items: Vec<BridgeFileDeliveryItem>,
}
pub enum BridgeAgentCardKind {
    Read,
    Receipt,
    FileDelivery,
}
pub struct BridgeAgentCard {
    pub file_delivery: Option<BridgeFileDeliveryCard>,
    pub read: Option<super::super::history::BridgeAiHistoryCard>,
    pub kind: BridgeAgentCardKind,
    pub title: String,
    pub receipt: Option<BridgeAgentReceiptView>,
}
pub enum BridgeAgentWriteState {
    Declined,
    Succeeded,
    Failed,
    Uncertain,
}
pub struct BridgeAgentReceiptView {
    pub action_label: String,
    pub tool: String,
    pub operation: i64,
    pub target: String,
    pub state: BridgeAgentWriteState,
    pub receipt_ref: Option<String>,
    pub reason: Option<String>,
    pub agenda_id: Option<String>,
}

#[derive(Clone, Copy)]
pub struct BridgeAgentTicket {
    pub turn_id: i64,
    pub ticket_id: i64,
    pub auth_generation: i64,
}
pub struct BridgeAgentConfirmationAgenda {
    pub action: String,
    pub is_task: bool,
    pub title: String,
    pub start: Option<String>,
    pub end: Option<String>,
    pub all_day: bool,
    pub course_name: Option<String>,
    pub note: Option<String>,
}
pub enum BridgeConfirmationFileWriteKind {
    UploadBhpan,
    SubmitSpoc,
    CloudPrint,
}
pub struct BridgeAgentConfirmationFileWrite {
    pub kind: BridgeConfirmationFileWriteKind,
    pub needs_local_file: bool,
    pub source_name: Option<String>,
    pub source_size: Option<i64>,
    pub source_origin: Option<String>,
    pub destination_label: String,
    pub resolved_name: Option<String>,
    pub deadline: Option<String>,
    pub allowed_extensions: Vec<String>,
    pub existing_submission: Option<String>,
    pub course_name: Option<String>,
    pub assignment_title: Option<String>,
}
pub struct BridgeAgentConfirmation {
    pub file_write: Option<BridgeAgentConfirmationFileWrite>,
    pub target: String,
    pub conflicts: Vec<String>,
    pub consequence: String,
    pub tool: String,
    pub is_local: bool,
    pub agenda: Option<BridgeAgentConfirmationAgenda>,
}
pub struct BridgeAgentConfirmationEdit {
    pub local_file_path: Option<String>,
    pub local_file_name: Option<String>,
    pub index: u32,
    pub title: Option<String>,
    pub start: Option<String>,
    pub end: Option<String>,
    pub all_day: Option<bool>,
    pub clear_course: bool,
    pub note: Option<String>,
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
    pub selected_indices: Option<Vec<u32>>,
    pub edits: Option<Vec<BridgeAgentConfirmationEdit>>,
    pub result: Option<BridgeAppResult>,
    pub impact: Option<String>,
    pub beijing: Option<crate::api::write::BridgeCgyySubmitReservationRequest>,
    pub hangzhou: Option<crate::api::write::BridgeHangzhouCgyyReservationRequest>,
    pub reason: Option<String>,
    pub exercise: Option<crate::api::mirrors::YgdkClockinSubmitRequest>,
    pub qr: Option<String>,
    pub course_id: Option<String>,
    pub route: Option<crate::api::mirrors::ConnectionMode>,
}
