//! 任务边界只传宿主需要的值。票据是暂停位置，不是账号凭据或学校操作参数。
use crate::api::{
    agenda::models::{BridgeAgendaContent, BridgeAgendaItem, BridgeAgendaTime},
    ai::{BridgeAiFailure, cards::BridgeAiSource},
    campus::BridgeLibraryLoans,
    client::{BridgeConnectionMode, BridgeErrorCode},
    read::{
        BridgeCallerPinnedCgyyOrder, BridgeCallerPinnedLibraryLoans, BridgeCgyyReservationTarget,
    },
    write::{BridgeCgyyReservationReceipt, BridgeLibraryLoanRenewRequest},
};

#[derive(Clone, Copy)]
pub enum BridgeTaskCategory {
    Classrooms,
    Calendar,
    Agenda,
    Loans,
    Venues,
    Assignments,
    Boya,
    Grades,
    Profile,
    CardBalance,
    UnreadMail,
    Network,
    Ihome,
    Exercise,
    Notices,
    Finance,
    Health,
    Files,
}
#[derive(Clone, Copy)]
pub enum BridgeTaskLocalStatus {
    Shown,
    Applied,
    Declined,
    Cancelled,
    Skipped,
    Handoff,
    Partial,
    Failed,
    Unknown,
}

/// 选择条件只用于查询，资料内容不通过此类型返回模型。
pub struct BridgeTaskRecord {
    pub topic: super::super::records::BridgeRecordTopic,
    pub page: Option<u16>,
    pub filter: Option<String>,
    pub extra: Option<String>,
    pub term: Option<String>,
    pub all_terms: bool,
    pub day: Option<String>,
    pub period: Option<String>,
    pub row: Option<u16>,
    pub card: Option<u16>,
}
#[derive(Clone, Copy)]
pub enum BridgeTaskPhase {
    Running,
    User,
    Authentication,
    Host,
    Executing,
    Checking,
    Finished,
}
#[derive(Clone, Copy)]
pub struct BridgeTaskTicket {
    pub task: u64,
    pub serial: u32,
}

pub struct BridgeTaskEntry {
    pub notice: bool,
    pub selection: Option<super::super::actions::BridgeAiStudySelection>,
}

#[expect(
    clippy::struct_excessive_bools,
    reason = "逐项对应任务授权，读权限与两种写能力相互独立"
)]
pub struct BridgeTaskAccess {
    pub guide: bool,
    pub memory: bool,
    pub account: String,
    pub generation: u64,
    pub service: String,
    pub binding: u64,
    pub enabled: bool,
    pub school: bool,
    pub records: bool,
    pub files: bool,
    pub agenda: bool,
    pub categories: Vec<BridgeTaskCategory>,
}

#[derive(Clone, Copy)]
pub enum BridgeTaskReadKind {
    Exams,
    Schedule,
    Busy,
    Free,
    Loans,
    Venues,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeTaskCoverage {
    Complete,
    Partial,
    Stale,
    Failed,
    Unsupported,
}
#[derive(Clone, Copy)]
pub enum BridgeTaskOrigin {
    Online,
    Cache,
    Local,
    Missing,
}
pub struct BridgeTaskRead {
    pub id: u32,
    pub kind: BridgeTaskReadKind,
    pub date: Option<String>,
    pub campus: Option<String>,
}
pub struct BridgeTaskVenue {
    pub levels: Vec<String>,
    pub start: BridgeAgendaTime,
    pub end: BridgeAgendaTime,
    pub available: bool,
    pub restriction: Option<String>,
    pub targets: Vec<BridgeCgyyReservationTarget>,
}
pub struct BridgeTaskReadResult {
    pub id: u32,
    pub coverage: BridgeTaskCoverage,
    pub resolved_route: Option<BridgeConnectionMode>,
    pub fetched_at_ms: Option<i64>,
    pub loans: Option<BridgeLibraryLoans>,
    pub venues: Vec<BridgeTaskVenue>,
}

#[derive(Clone, Copy)]
pub enum BridgeTaskActionKind {
    Renew,
    Reserve,
    Todo,
    Event,
}
/// 仅执行器接收原路线和业务身份。用户卡片通过短引用查展示行。
pub struct BridgeTaskAction {
    pub kind: BridgeTaskActionKind,
    pub reference: Option<String>,
    pub expected_route: Option<BridgeConnectionMode>,
    pub loan: Option<BridgeLibraryLoanRenewRequest>,
    pub targets: Vec<BridgeCgyyReservationTarget>,
    pub content: Option<BridgeAgendaContent>,
    pub order_id: Option<i32>,
}
pub enum BridgeTaskMemoryOp {
    Save,
    Forget,
    Recall,
}
pub struct BridgeTaskMemory {
    pub operation: BridgeTaskMemoryOp,
    pub topic: Option<String>,
    pub kind: Option<super::super::memory::BridgeAiMemoryKind>,
    pub text: Option<String>,
    pub study: Option<super::super::memory::BridgeAiMemoryStudy>,
}
pub enum BridgeTaskNeedKind {
    Overview,
    Classrooms,
    Memory,
    Guide,
    Study,
    Schedule,
    Business,
    Records,
    Permission,
    Authentication,
    Reads,
    Selection,
    Confirmation,
    Review,
    Submit,
    Check,
}
pub struct BridgeTaskNeed {
    pub campus: Option<super::super::campus::BridgeAiCampus>,
    pub memory: Option<BridgeTaskMemory>,
    pub guide: Option<super::super::guide::BridgeGuidePlan>,
    pub business: Option<super::super::business::BridgeAiBusinessDecision>,
    pub records: Option<Vec<BridgeTaskRecord>>,
    pub ticket: BridgeTaskTicket,
    pub kind: BridgeTaskNeedKind,
    pub category: Option<BridgeTaskCategory>,
    pub required_categories: Vec<BridgeTaskCategory>,
    pub reads: Vec<BridgeTaskRead>,
    pub action: Option<BridgeTaskAction>,
    pub choices: Vec<String>,
}

pub struct BridgeTaskReview {
    pub same_target: bool,
    pub eligible: bool,
    pub already_exists: bool,
}
#[derive(Clone, Copy)]
pub enum BridgeTaskOutcome {
    NotSent,
    Rejected,
    Unknown,
    Submitted,
    Created,
}
pub struct BridgeTaskResult {
    pub outcome: BridgeTaskOutcome,
    pub resolved_route: Option<BridgeConnectionMode>,
    pub error_code: Option<BridgeErrorCode>,
    pub cgyy_receipt: Option<BridgeCgyyReservationReceipt>,
    pub agenda_item: Option<BridgeAgendaItem>,
}
pub struct BridgeTaskCheck {
    pub loans: Option<BridgeCallerPinnedLibraryLoans>,
    pub order: Option<BridgeCallerPinnedCgyyOrder>,
}
pub enum BridgeTaskReplyKind {
    Local,
    Permission,
    PermissionSaved,
    Authenticate,
    Authenticated,
    Reads,
    Selection,
    Confirmation,
    Review,
    Result,
    Check,
    Cancel,
    Interrupted,
}
/// 允许模型读取的单条脱敏业务事实，不含真实学校或数据库原始 ID。
pub struct BridgeTaskFactEntry {
    pub reference: Option<String>,
    pub title: String,
    pub detail: String,
    pub location: Option<String>,
    pub source: Option<String>,
}
/// 回传当前页状态、展示条数及白名单脱敏条目。Rust 侧统一做隐私校验与限长。
pub struct BridgeTaskRecordResult {
    pub state: super::super::records::BridgeRecordState,
    pub visible: u32,
    pub range: Option<String>,
    pub note: Option<String>,
    pub items: Vec<BridgeTaskFactEntry>,
    pub truncated: bool,
}
pub struct BridgeTaskReply {
    pub recalled: Option<String>,
    pub record_results: Option<Vec<BridgeTaskRecordResult>>,
    pub local_status: Option<BridgeTaskLocalStatus>,
    pub local_summary: Option<String>,
    pub kind: BridgeTaskReplyKind,
    pub accepted: Option<bool>,
    pub reference: Option<String>,
    pub reads: Vec<BridgeTaskReadResult>,
    pub review: Option<BridgeTaskReview>,
    pub result: Option<BridgeTaskResult>,
    pub check: Option<BridgeTaskCheck>,
}

#[derive(Clone)]
pub struct BridgeTaskEvidence {
    pub source: BridgeAiSource,
    pub origin: BridgeTaskOrigin,
    pub coverage: BridgeTaskCoverage,
    pub route: Option<BridgeConnectionMode>,
    pub verified_at_ms: Option<i64>,
    pub ttl_seconds: Option<i64>,
}
#[derive(Default)]
pub struct BridgeTaskRow {
    pub reference: Option<String>,
    pub title: String,
    pub date: Option<String>,
    pub start: Option<BridgeAgendaTime>,
    pub end: Option<BridgeAgendaTime>,
    pub not_arranged: bool,
    pub remaining: Option<u32>,
    pub available: Option<bool>,
    pub restriction: Option<String>,
}
pub struct BridgeTaskCard {
    pub query_id: u32,
    pub kind: BridgeTaskReadKind,
    pub resolved_route: Option<BridgeConnectionMode>,
    pub coverage: BridgeTaskCoverage,
    pub sources: Vec<BridgeTaskEvidence>,
    pub fetched_at_ms: Option<i64>,
    pub rows: Vec<BridgeTaskRow>,
}
pub enum BridgeTaskFinding {
    Eligible,
    SameDay,
    Later,
    Ineligible,
    Unknown,
    Excluded,
    Unavailable,
    Restricted,
    OutsideWindow,
    Conflict,
}
pub struct BridgeTaskMatch {
    pub reference: String,
    pub finding: BridgeTaskFinding,
}
pub struct BridgeTaskSummary {
    pub next_exam: Option<String>,
    pub next_exam_start: Option<BridgeAgendaTime>,
    pub boundary: Option<String>,
    pub loans: Vec<BridgeTaskMatch>,
    pub venues: Vec<BridgeTaskMatch>,
}
pub struct BridgeTaskDelivery {
    pub cards: Vec<BridgeTaskCard>,
    pub summary: BridgeTaskSummary,
}
pub enum BridgeTaskWriteStatus {
    NotExecuted,
    NotSent,
    PossiblySent,
    Rejected,
    Unknown,
    Verified,
}
pub struct BridgeTaskReceipt {
    pub index: u32,
    pub kind: BridgeTaskActionKind,
    pub status: BridgeTaskWriteStatus,
    pub reference: Option<String>,
    pub resolved_route: Option<BridgeConnectionMode>,
    pub order_id: Option<i32>,
    pub due_date: Option<String>,
    pub start: Option<BridgeAgendaTime>,
    pub end: Option<BridgeAgendaTime>,
    pub error_code: Option<BridgeErrorCode>,
    pub outcome: Option<BridgeTaskOutcome>,
}
pub struct BridgeTaskUsage {
    pub requests: u32,
    pub tools: u32,
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
}
pub enum BridgeTaskStop {
    Denied,
    Unrelated,
    Incomplete,
    Unsupported,
    Ineligible,
    Changed,
    Conflict,
    NoMatch,
    Duplicate,
    Rejected,
    Pending,
    Cancelled,
    Unknown,
    Failed,
    Finished,
}
pub enum BridgeTaskError {
    Model,
    Budget,
    InvalidCall,
    RepeatedCall,
    InvalidReply,
    Waiting,
    Finished,
}
pub struct BridgeTaskFinished {
    pub message: Option<String>,
    pub local_status: Option<BridgeTaskLocalStatus>,
    pub stop: Option<BridgeTaskStop>,
    pub error: Option<BridgeTaskError>,
    pub failure: Option<BridgeAiFailure>,
    pub history_saved: Option<bool>,
}
pub enum BridgeTaskEventKind {
    Progress,
    Card,
    Need,
    Receipt,
    Usage,
    Finished,
}
pub struct BridgeTaskEvent {
    pub kind: BridgeTaskEventKind,
    pub phase: BridgeTaskPhase,
    pub delivery: Option<BridgeTaskDelivery>,
    pub need: Option<BridgeTaskNeed>,
    pub receipt: Option<BridgeTaskReceipt>,
    pub usage: Option<BridgeTaskUsage>,
    pub finished: Option<BridgeTaskFinished>,
}

/// 排期卡与本机执行结果分开交付，模型不能提供回执。
pub struct BridgeTaskPlan {
    pub card: Option<super::super::cards::BridgeAiCard>,
    pub receipt: Option<super::super::actions::BridgeAiAgendaReceipt>,
}
