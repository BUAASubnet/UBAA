use flutter_rust_bridge::frb;
pub use ubaa_ai::{
    ConversationSummary, HistoryCardKind, HistoryCoverage, PersonalMemory, RecordingPoint,
    agent::{
        runtime::{
            AgentHistory, ConfirmationAgenda, DataScope, FileWriteKind, HistoryExchange,
            ToolStepState,
        },
        tools::{Academic, Campus},
    },
    probe::Support,
    provider::{Dialect, DiscoveredModels, ProtocolFamily, ProviderIssue},
};
pub use ubaa_core::facade::app_service::{
    AppAnnouncementLevel, AppUpdateStatus, CounterEvent, CounterResult, EraseAttempt, ErrorEvent,
    Feature, Platform, Route, Surface, TimingBucket, TimingMetric, UpdateActiveSource,
    UpdateDownloadSource,
};
pub use ubaa_core::facade::{
    AccountScope, ActionEligibility, AgendaEditScope, AgendaKind, AgendaSyncAction,
    AgendaSyncPhase, AgendaSyncStatus, BhpanCapabilities, BhpanCapability,
    BhpanDownloadPreparation, BhpanDownloadReceipt, BhpanItem, BhpanItemKind, BhpanListRange,
    BhpanPage, BhpanPermission, BhpanRootKind, BhpanScope, BhpanShare, BhpanShareDelivery,
    BhpanSize, BhpanTransferPhase, BhpanTransferProgress, BhpanWriteReceipt, BykcChosenCourse,
    BykcCourse, BykcCourseAttendanceDisplay, BykcCourseCatalogItem, BykcCourseCatalogPage,
    BykcCourseCategory, BykcCourseFullDetail, BykcCourseImage, BykcCourseStatus,
    BykcCourseSubCategory, BykcSignConfig, BykcSignPoint, BykcSignRequest, BykcStatistic,
    BykcStatistics, BykcUserProfile, CacheCompleteness, CacheError, CachedTodaySchedule,
    CachedWeekSchedule, CampusAmount, CampusArea, CampusPreference, CaptchaFrame,
    CgyyCancelOrderRequest, CgyyCancelOrderTarget, CgyyDayInfo, CgyyOrder, CgyyOrderState,
    CgyyOrdersPage, CgyyPurposeSource, CgyyPurposeType, CgyyPurposeTypes, CgyyReservationPreflight,
    CgyyReservationReceipt, CgyyReservationSelection, CgyyReservationTarget, CgyySlotStatus,
    CgyySpaceAvailability, CgyyTimeSlot, CgyyVenueSite, ChangedGradeScore, ClassChapter,
    ClassQuestion, ClassSlide, ClassSummary, ClassroomCourseSession, ClassroomDetail,
    ClassroomInfo, ClassroomNotesExportOptions, ClassroomNotesFormat, ClassroomNotesMetadata,
    ClassroomSlideExportItem, ClassroomSlideExportPhase, ClassroomSlideExportPlan,
    ClassroomSlideExportProgress, ClassroomSlidePdfReceipt, ConnectionMode, CourseClass,
    DormitoryInfo, DormitorySnapshot, ElectricityMeter, ErrorKind, EvaluationCourse,
    EvaluationCourseOutcome, EvaluationCourseResult, EvaluationCoursesResponse, EvaluationProgress,
    EvaluationSubmitCoursesRequest, EvaluationSubmitTarget, Exam, ExamArrangement, FinanceIncome,
    FinanceIncomes, FinancePrivateReimbursement, FinancePrivateReimbursements,
    FinanceReimbursementStatus, FormattedClassroomNotes, Grade, GradeBaselineDegree,
    GradeComparison, GradeData, GradeOverview, GradeScoreBaseline, GradeScoreEntry,
    GradeScoreNotice, GradeStatistics, GradeTermStatistics, HangzhouCgyyCancelRequest,
    HangzhouCgyyReservationReceipt, HealthCloudEvent, HealthCloudPage, HealthCloudReport,
    HealthCloudYear, IhomeAppeal, IhomeCategory, IhomeConfig, IhomeCreateAppealRequest, IhomeEntry,
    IhomeEvaluation, IhomeFilter, IhomeHistory, IhomeNotice, IhomePage,
    IhomePendingEvaluationDepartment, IhomeQuery, IhomeReaction, IhomeReply, IhomeScope,
    IhomeSubmitEvaluationRequest, InitializationFailure, InteractiveRouteState,
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeProblem,
    JudgeSubmissionStatus, LibBookArea, LibBookAreaSchedule, LibBookBooking, LibBookBookingsPage,
    LibBookCancelRequest, LibBookDaySchedule, LibBookLibrary, LibBookReserveRequest, LibBookSeat,
    LibBookStorey, LibBookTimeSlot, LibraryLoan, LibraryLoanRenewRequest, LibraryLoanStatus,
    LibraryLoans, LoginReadiness, MeterKind, NetworkProductUsage, NetworkState, NetworkUsage,
    PlaybackKind, PlaybackSource, PortalProfile, PrintDocument, PrintRecord, PrintRecords,
    PrintStation, ReminderChannel, ReminderSource, RepairAppointmentForm, RepairChoice,
    RepairCreateInput, RepairCreated, RepairDetail, RepairField, RepairImage, RepairKind,
    RepairListQuery, RepairOption, RepairPage, RepairPhoto, RepairPhotoUpload, RepairProgress,
    RepairRecord, RepairRequestForm, RepairReviewInput, RepairReviewState, RepairReviewTarget,
    RepairReviewView, RepairScores, RouteLoginState, ScannedSigninQr, SchoolAgendaKey, SectionTime,
    SigninActionResult, SigninAttendanceCourses, SigninAttendanceRecord, SigninClass, SigninCourse,
    SigninCourseAttendance, SigninQr, SigninTerm, SlideTimeline, SpocAssignmentDetail,
    SpocAssignmentSummary, SpocAssignments, SpocAttachment, SpocCourse, SpocCourseFile,
    SpocDownloadReceipt, SpocSubmissionStatus, SpocSubmitAction, SpocSubmitReceipt,
    SpocSubmittedFile, StudentKind, TeachingWeekPattern, Term, TodayClass, Transcript,
    TranscriptSegment, UndergraduateGradeStatistics, UserProfile, ValueDomain, Week,
    WeeklySchedule, YgdkClockinSubmitRequest, YgdkItem, YgdkOverview, YgdkPhotoUpload, YgdkRecord,
    YgdkRecordsPage, YgdkSubmitTarget, YgdkTermSummary,
};
pub use ubaa_core::facade::{
    MailAddress, MailAttachmentMeta, MailBindingStatus, MailComposeAttachment, MailComposeRequest,
    MailDetail, MailDraftSaved, MailEnvelope, MailFolder, MailFolderKind, MailInboxSnapshot,
    MailInlineAsset, MailQuery, MailReplyTemplate, MailSendOutcome, MailSendStatus, MailTarget,
    MailTrashOutcome, MailTrashStatus,
};
pub use ubaa_core::notifications::SeededGradeBaseline;
pub use ubaa_tools::backend::Space;

#[frb(mirror(CacheError))]
pub enum _CacheError {
    Unavailable,
    Busy,
    InvalidInput,
    Corrupt,
    UnsupportedVersion,
    Inactive,
    Superseded,
    Capacity,
}

#[frb(mirror(CacheCompleteness))]
pub enum _CacheCompleteness {
    Complete,
    Partial,
}

#[frb(mirror(ErrorKind))]
pub enum _ErrorKind {
    Input,
    Authentication,
    Network,
    Upstream,
    Parse,
    Internal,
}

#[frb(mirror(InitializationFailure))]
pub enum _InitializationFailure {
    Configuration,
    Session,
    ResourceBusy,
    ComponentUnavailable,
}

#[frb(mirror(CachedTodaySchedule))]
pub struct _CachedTodaySchedule {
    pub classes: Vec<TodayClass>,
    pub date: String,
    pub fetched_at: i64,
    pub complete: bool,
}

#[frb(mirror(CachedWeekSchedule))]
pub struct _CachedWeekSchedule {
    pub schedule: WeeklySchedule,
    pub fetched_at: i64,
    pub complete: bool,
}

#[frb(mirror(AgendaKind))]
pub enum _AgendaKind {
    Event,
    Task,
}

#[frb(mirror(AgendaEditScope))]
pub enum _AgendaEditScope {
    This,
    ThisAndFuture,
    All,
}

#[frb(mirror(SchoolAgendaKey))]
pub struct _SchoolAgendaKey {
    pub source: String,
    pub upstream_id: String,
}

#[frb(mirror(TeachingWeekPattern))]
pub enum _TeachingWeekPattern {
    Every,
    Odd,
    Even,
}

#[frb(mirror(AgendaSyncAction))]
pub enum _AgendaSyncAction {
    Pull,
    Push,
    CreateConfirmed,
}

#[frb(mirror(AgendaSyncPhase))]
pub enum _AgendaSyncPhase {
    Idle,
    Connecting,
    Locating,
    CreatingDirectory,
    Downloading,
    Uploading,
    Verifying,
}

#[frb(mirror(AgendaSyncStatus))]
pub enum _AgendaSyncStatus {
    UpToDate,
    Pending,
    NeedsCreation,
    LocationUnknown,
    Unverified,
    Failed,
    Conflict,
    OutcomeUnknown,
}

#[frb(mirror(CaptchaFrame))]
pub struct _CaptchaFrame {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

#[frb(mirror(InteractiveRouteState))]
pub enum _InteractiveRouteState {
    Prepared,
    CaptchaRequired,
    Ready,
    Failed,
}

#[frb(mirror(AppUpdateStatus))]
pub enum _AppUpdateStatus {
    UpToDate,
    UpdateAvailable,
    UpdateRequired,
    Unknown,
}

#[frb(mirror(AppAnnouncementLevel))]
pub enum _AppAnnouncementLevel {
    Popup,
    Banner,
}

#[frb(mirror(UpdateDownloadSource))]
pub enum _UpdateDownloadSource {
    BhpanOnly,
    BhpanWithMirrorFallback,
    MirrorOnly,
}

#[frb(mirror(UpdateActiveSource))]
pub enum _UpdateActiveSource {
    Bhpan,
    Mirror,
}

#[frb(mirror(EraseAttempt))]
pub enum _EraseAttempt {
    NotAttempted,
    Completed,
    Pending,
}

#[frb(mirror(PersonalMemory))]
pub struct _PersonalMemory {
    pub id: String,
    pub content: String,
    pub updated_at_ms: i64,
}

#[frb(mirror(ConversationSummary))]
pub struct _ConversationSummary {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    pub service: String,
}

#[frb(mirror(HistoryCoverage))]
pub enum _HistoryCoverage {
    Complete,
    Partial,
    Stale,
    Failed,
    Unsupported,
}

#[frb(mirror(HistoryCardKind))]
pub enum _HistoryCardKind {
    Exams,
    Schedule,
    Busy,
    Free,
    Loans,
    Venues,
    Renewed,
    Reserved,
    Todo,
    Event,
    Operation,
    Academic,
    Grades,
    Boya,
    Evaluations,
    Recording,
    Assignments,
    Classrooms,
    Seats,
    Bookings,
}

#[frb(mirror(RecordingPoint))]
pub struct _RecordingPoint {
    pub kcid: String,
    pub course_id: String,
    pub sub_id: String,
    pub seconds: u32,
}

#[frb(mirror(DiscoveredModels))]
pub struct _DiscoveredModels {
    pub protocol: ProtocolFamily,
    pub models: Vec<String>,
}

#[frb(mirror(Academic))]
pub enum _Academic {
    Unknown,
    Undergraduate,
    Graduate,
}

#[frb(mirror(Campus))]
pub enum _Campus {
    Beijing,
    Hangzhou,
    Unknown,
}

#[frb(mirror(DataScope))]
pub enum _DataScope {
    Agenda,
    Memory,
    SchoolCache,
}

#[frb(mirror(ToolStepState))]
pub enum _ToolStepState {
    Running,
    Done,
    Failed,
}

#[frb(mirror(FileWriteKind))]
pub enum _FileWriteKind {
    UploadBhpan,
    SubmitSpoc,
    CloudPrint,
}

#[frb(mirror(ConfirmationAgenda))]
pub struct _ConfirmationAgenda {
    pub action: String,
    pub is_task: bool,
    pub title: String,
    pub start: Option<String>,
    pub end: Option<String>,
    pub all_day: bool,
    pub course_name: Option<String>,
    pub note: Option<String>,
}

#[frb(mirror(HistoryExchange))]
pub struct _HistoryExchange {
    pub prompt: String,
    pub answer: String,
}

#[frb(mirror(AgentHistory))]
pub struct _AgentHistory {
    pub account_id: String,
    pub recipient_id: String,
    pub session_id: String,
    pub exchanges: Vec<HistoryExchange>,
}

#[frb(mirror(Space))]
pub struct _Space {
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

#[frb(mirror(UndergraduateGradeStatistics))]
pub struct _UndergraduateGradeStatistics {
    pub course_count: u32,
    pub total_credits: Option<f64>,
    pub gpa: Option<f64>,
    pub weighted_average: Option<f64>,
    pub arithmetic_average: Option<f64>,
    pub participating_credits: f64,
    pub gpa_points_sum: f64,
    pub weighted_score_sum: f64,
    pub arithmetic_score_sum: f64,
    pub scored_course_count: u32,
}

#[frb(mirror(Platform))]
pub enum _Platform {
    Android,
    Ios,
    Ohos,
    Macos,
    Windows,
    Linux,
}

#[frb(mirror(Surface))]
pub enum _Surface {
    Gui,
    Command,
}

#[frb(mirror(CounterEvent))]
pub enum _CounterEvent {
    AppStarted,
    AuthStarted,
    AuthSucceeded,
    SessionExpired,
    RouteResolved,
    FeatureLoaded,
    WriteCompleted,
    FeatureOpened,
    RouteFallback,
    AuthRecovered,
    CacheRead,
}

#[frb(mirror(Feature))]
pub enum _Feature {
    App,
    Auth,
    Schedule,
    Exam,
    Grades,
    Bykc,
    Classroom,
    Spoc,
    Judge,
    Libbook,
    Signin,
    Cgyy,
    HangzhouCgyy,
    Ygdk,
    Evaluation,
    CloudPrint,
    Bhpan,
    Ihome,
    Portal,
    Network,
    Finance,
    HealthCloud,
    LibraryLoans,
    Dormitory,
    Repair,
    Mail,
    Assistant,
    Agenda,
    CourseHub,
    AppUpdate,
    Widget,
}

#[frb(mirror(Route))]
pub enum _Route {
    Direct,
    Webvpn,
    None,
}

#[frb(mirror(CounterResult))]
pub enum _CounterResult {
    Success,
    Empty,
    Failure,
    Partial,
}

#[frb(mirror(ErrorEvent))]
pub enum _ErrorEvent {
    AuthFailed,
    FeatureFailed,
    WriteFailed,
    UiErrorShown,
    Crash,
}

#[frb(mirror(TimingMetric))]
pub enum _TimingMetric {
    ColdStart,
    FirstContent,
    Auth,
    FeatureLoad,
    WriteCommit,
    AssistantTurn,
}

#[frb(mirror(TimingBucket))]
pub enum _TimingBucket {
    Lt250,
    Lt500,
    Lt1000,
    Lt2000,
    Lt5000,
    Lt10000,
    Ge10000,
}

#[frb(mirror(UserProfile))]
pub struct _UserProfile {
    pub id_card_type: Option<String>,
    pub id_card_type_name: Option<String>,
    pub phone: Option<String>,
    pub school_id: Option<String>,
    pub name: Option<String>,
    pub id_card_number: Option<String>,
    pub email: Option<String>,
    pub username: Option<String>,
}

#[frb(mirror(ConnectionMode))]
pub enum _ConnectionMode {
    Direct,
    WebVpn,
}

#[frb(mirror(NetworkState))]
pub enum _NetworkState {
    Campus,
    OffCampus,
    Unknown,
}

#[frb(mirror(LoginReadiness))]
pub enum _LoginReadiness {
    AllReady,
    Partial,
    NoneReady,
}

#[frb(mirror(RouteLoginState))]
pub enum _RouteLoginState {
    Ready,
    Failed,
}

#[frb(mirror(StudentKind))]
pub enum _StudentKind {
    Undergraduate,
    Graduate,
}

#[frb(mirror(CampusArea))]
pub enum _CampusArea {
    Beijing,
    Hangzhou,
}

#[frb(mirror(CampusPreference))]
pub enum _CampusPreference {
    Auto,
    Beijing,
    Hangzhou,
}

#[frb(mirror(AccountScope))]
pub struct _AccountScope {
    pub academic: Option<StudentKind>,
    pub detected_campus: Option<CampusArea>,
    pub campus_preference: CampusPreference,
}

#[frb(mirror(PortalProfile))]
pub struct _PortalProfile {
    pub identity: String,
    pub department: String,
    pub fetched_at: i64,
}

#[frb(mirror(CampusAmount))]
pub struct _CampusAmount {
    pub value: String,
    pub unit: String,
}

#[frb(mirror(NetworkProductUsage))]
pub struct _NetworkProductUsage {
    pub product_name: String,
    pub used: CampusAmount,
    pub free_remaining: Option<CampusAmount>,
    pub billable_remaining: Option<CampusAmount>,
}

#[frb(mirror(NetworkUsage))]
pub struct _NetworkUsage {
    pub products: Vec<NetworkProductUsage>,
    pub remaining_excludes_packages: bool,
    pub fetched_at: i64,
}

#[frb(mirror(LibraryLoanStatus))]
pub enum _LibraryLoanStatus {
    Normal,
    Soon,
    Overdue,
    Other,
}

#[frb(mirror(LibraryLoan))]
pub struct _LibraryLoan {
    pub id: String,
    pub title: String,
    pub author: Option<String>,
    pub loan_date: Option<String>,
    pub due_date: Option<String>,
    pub renew_times: Option<u32>,
    pub can_renew_times: Option<u32>,
    pub status: LibraryLoanStatus,
    pub location: Option<String>,
}

#[frb(mirror(LibraryLoans))]
pub struct _LibraryLoans {
    pub entries: Vec<LibraryLoan>,
    pub total: u32,
}

#[frb(mirror(LibraryLoanRenewRequest))]
pub struct _LibraryLoanRenewRequest {
    pub loan_id: String,
    pub due_date: Option<String>,
    pub renew_times: Option<u32>,
    pub can_renew_times: Option<u32>,
}

#[frb(mirror(Term))]
pub struct _Term {
    pub item_code: String,
    pub item_name: String,
    pub selected: bool,
    pub item_index: i32,
}

#[frb(mirror(Week))]
pub struct _Week {
    pub start_date: String,
    pub end_date: String,
    pub term: String,
    pub cur_week: bool,
    pub serial_number: i32,
    pub name: String,
}

#[frb(mirror(CourseClass))]
pub struct _CourseClass {
    pub course_code: String,
    pub course_name: String,
    pub course_serial_no: Option<String>,
    pub credit: Option<String>,
    pub begin_time: Option<String>,
    pub end_time: Option<String>,
    pub begin_section: Option<i32>,
    pub end_section: Option<i32>,
    pub place_name: Option<String>,
    pub weeks_and_teachers: Option<String>,
    pub teaching_target: Option<String>,
    pub color: Option<String>,
    pub day_of_week: Option<i32>,
}

#[frb(mirror(SectionTime))]
pub struct _SectionTime {
    pub section: i32,
    pub start: Option<String>,
    pub end: Option<String>,
}

#[frb(mirror(WeeklySchedule))]
pub struct _WeeklySchedule {
    pub arranged_list: Vec<CourseClass>,
    pub code: String,
    pub name: String,
    pub section_times: Vec<SectionTime>,
}

#[frb(mirror(TodayClass))]
pub struct _TodayClass {
    pub biz_name: String,
    pub place: Option<String>,
    pub time: Option<String>,
    pub short_name: Option<String>,
}

#[frb(mirror(Exam))]
pub struct _Exam {
    pub course_name: String,
    pub course_no: Option<String>,
    pub exam_time_description: Option<String>,
    pub exam_date: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
    pub exam_place: Option<String>,
    pub exam_seat_no: Option<String>,
    pub week: Option<i32>,
    pub exam_status: Option<i32>,
    pub exam_type: Option<String>,
    pub task_id: Option<String>,
}

#[frb(mirror(ExamArrangement))]
pub struct _ExamArrangement {
    pub arranged: Vec<Exam>,
    pub not_arranged: Vec<Exam>,
}

#[frb(mirror(Grade))]
pub struct _Grade {
    pub course_name: Option<String>,
    pub course_code: Option<String>,
    pub credit: Option<f64>,
    pub score: Option<String>,
    pub grade_point: Option<String>,
    pub course_type: Option<String>,
    pub score_type: Option<String>,
    pub term_code: Option<String>,
}

#[frb(mirror(GradeStatistics))]
pub struct _GradeStatistics {
    pub gpa: Option<f64>,
    pub average_score: Option<f64>,
    pub gpa_credits: f64,
    pub average_credits: f64,
}

#[frb(mirror(GradeData))]
pub struct _GradeData {
    pub statistics: Option<GradeStatistics>,
    pub undergraduate_statistics: Option<UndergraduateGradeStatistics>,
    pub term_code: String,
    pub grades: Vec<Grade>,
}

#[frb(mirror(GradeTermStatistics))]
pub struct _GradeTermStatistics {
    pub term_code: String,
    pub term_name: String,
    pub statistics: GradeStatistics,
}

#[frb(mirror(GradeOverview))]
pub struct _GradeOverview {
    pub graduate: bool,
    pub grades: Vec<Grade>,
    pub statistics: Option<GradeStatistics>,
    pub terms: Vec<GradeTermStatistics>,
}

#[frb(mirror(ClassroomInfo))]
pub struct _ClassroomInfo {
    pub id: String,
    pub floor_id: String,
    pub name: String,
    pub available_sections: String,
}

#[frb(mirror(ClassroomDetail))]
pub struct _ClassroomDetail {
    pub code: i32,
    pub message: String,
    pub campus_name: String,
    pub building_name: String,
    pub room_name: String,
    pub capacity: Option<i32>,
    pub week_label: String,
    pub anchor_date: String,
    pub weekdays: Vec<String>,
    pub sessions: Vec<ClassroomCourseSession>,
}

#[frb(mirror(ClassroomCourseSession))]
pub struct _ClassroomCourseSession {
    pub weekday: i32,
    pub start_section: i32,
    pub section_count: i32,
    pub name: String,
}

#[frb(mirror(SigninClass))]
pub struct _SigninClass {
    pub course_id: String,
    pub course_name: String,
    pub class_begin_time: String,
    pub class_end_time: String,
    pub sign_status: Option<i32>,
    pub signin_eligibility: ActionEligibility,
    pub signin_target: Option<String>,
}

#[frb(mirror(SigninQr))]
pub struct _SigninQr {
    pub content: String,
    pub timestamp: i64,
}

#[frb(mirror(SigninTerm))]
pub struct _SigninTerm {
    pub code: String,
    pub name: String,
    pub begin_date: String,
    pub end_date: String,
    pub is_current: bool,
}

#[frb(mirror(SigninCourse))]
pub struct _SigninCourse {
    pub course_id: String,
    pub course_name: String,
    pub teacher_name: String,
    pub begin_date: String,
    pub end_date: String,
}

#[frb(mirror(SigninAttendanceCourses))]
pub struct _SigninAttendanceCourses {
    pub terms: Vec<SigninTerm>,
    pub selected_term_code: String,
    pub courses: Vec<SigninCourse>,
}

#[frb(mirror(SigninAttendanceRecord))]
pub struct _SigninAttendanceRecord {
    pub course_sched_id: String,
    pub teach_time: String,
    pub class_begin_time: String,
    pub class_end_time: String,
    pub sign_status: Option<i32>,
}

#[frb(mirror(SigninCourseAttendance))]
pub struct _SigninCourseAttendance {
    pub course_id: String,
    pub records: Vec<SigninAttendanceRecord>,
    pub total_count: u32,
    pub attended_count: u32,
    pub absent_count: u32,
    pub unknown_count: u32,
}

#[frb(mirror(ActionEligibility))]
pub enum _ActionEligibility {
    Allowed,
    Denied,
    Unknown,
}

#[frb(mirror(SpocSubmissionStatus))]
pub enum _SpocSubmissionStatus {
    Submitted,
    Unsubmitted,
    Unknown,
}

#[frb(mirror(SpocAssignmentSummary))]
pub struct _SpocAssignmentSummary {
    pub assignment_id: String,
    pub course_id: String,
    pub course_name: String,
    pub teacher_name: Option<String>,
    pub title: String,
    pub start_time: Option<String>,
    pub due_time: Option<String>,
    pub score: Option<String>,
    pub submission_status: SpocSubmissionStatus,
    pub submission_status_text: String,
}

#[frb(mirror(SpocAssignments))]
pub struct _SpocAssignments {
    pub term_code: String,
    pub term_name: Option<String>,
    pub assignments: Vec<SpocAssignmentSummary>,
}

#[frb(mirror(SpocAttachment))]
pub struct _SpocAttachment {
    pub file_id: String,
    pub file_name: Option<String>,
    pub size_text: Option<String>,
    pub extension: Option<String>,
}

#[frb(mirror(SpocSubmittedFile))]
pub struct _SpocSubmittedFile {
    pub file_id: String,
    pub file_name: Option<String>,
}

#[frb(mirror(SpocSubmitAction))]
pub struct _SpocSubmitAction {
    pub assignment_id: String,
    pub course_id: String,
    pub allowed_extensions: Vec<String>,
    pub max_submissions: Option<u32>,
    pub due_time: Option<String>,
    pub late_submission_deadline: Option<String>,
}

#[frb(mirror(SpocAssignmentDetail))]
pub struct _SpocAssignmentDetail {
    pub assignment_id: String,
    pub course_id: String,
    pub course_name: String,
    pub teacher_name: Option<String>,
    pub title: String,
    pub start_time: Option<String>,
    pub due_time: Option<String>,
    pub score: Option<String>,
    pub submission_status: SpocSubmissionStatus,
    pub submission_status_text: String,
    pub content_plain_text: Option<String>,
    pub submitted_at: Option<String>,
    pub attachment: Option<SpocAttachment>,
    pub submitted_file: Option<SpocSubmittedFile>,
    pub submission_count: Option<u32>,
    pub submit_modes: Vec<String>,
    pub allowed_extensions: Vec<String>,
    pub max_submissions: Option<u32>,
    pub is_group_assignment: bool,
    pub late_submission_deadline: Option<String>,
    pub submit_action: Option<SpocSubmitAction>,
    pub submit_unavailable_reason: Option<String>,
}

#[frb(mirror(SpocCourse))]
pub struct _SpocCourse {
    pub course_id: String,
    pub name: String,
    pub teacher: Option<String>,
    pub course_code: Option<String>,
}

#[frb(mirror(SpocCourseFile))]
pub struct _SpocCourseFile {
    pub id: String,
    pub name: String,
    pub is_folder: bool,
    pub size_text: Option<String>,
    pub extension: Option<String>,
    pub uploaded_at_text: Option<String>,
    pub download_allowed: bool,
    pub batch_download_allowed: bool,
}

#[frb(mirror(SpocDownloadReceipt))]
pub struct _SpocDownloadReceipt {
    pub file_name: String,
    pub byte_len: i64,
}

#[frb(mirror(SpocSubmitReceipt))]
pub struct _SpocSubmitReceipt {
    pub submitted_at: Option<String>,
    pub file_name: String,
    pub file_id: String,
}

#[frb(mirror(JudgeSubmissionStatus))]
pub enum _JudgeSubmissionStatus {
    Submitted,
    Partial,
    Unsubmitted,
    Unknown,
}

#[frb(mirror(JudgeAssignmentSummary))]
pub struct _JudgeAssignmentSummary {
    pub course_id: String,
    pub course_name: String,
    pub assignment_id: String,
    pub title: String,
    pub start_time: Option<String>,
    pub due_time: Option<String>,
    pub max_score: Option<String>,
    pub my_score: Option<String>,
    pub total_problems: i32,
    pub submitted_count: i32,
    pub submission_status: JudgeSubmissionStatus,
    pub submission_status_text: String,
}

#[frb(mirror(JudgeAssignmentKey))]
pub struct _JudgeAssignmentKey {
    pub course_id: String,
    pub assignment_id: String,
}

#[frb(mirror(JudgeProblem))]
pub struct _JudgeProblem {
    pub name: String,
    pub score: Option<String>,
    pub max_score: Option<String>,
    pub status: JudgeSubmissionStatus,
    pub status_text: String,
}

#[frb(mirror(JudgeAssignmentDetail))]
pub struct _JudgeAssignmentDetail {
    pub course_id: String,
    pub course_name: String,
    pub assignment_id: String,
    pub title: String,
    pub start_time: Option<String>,
    pub due_time: Option<String>,
    pub max_score: Option<String>,
    pub my_score: Option<String>,
    pub total_problems: i32,
    pub submitted_count: i32,
    pub submission_status: JudgeSubmissionStatus,
    pub submission_status_text: String,
    pub problems: Vec<JudgeProblem>,
    pub content_plain_text: Option<String>,
}

#[frb(mirror(PlaybackKind))]
pub enum _PlaybackKind {
    Teacher,
    Slides,
    Student,
}

#[frb(mirror(PlaybackSource))]
pub struct _PlaybackSource {
    pub kind: PlaybackKind,
    pub url: String,
    pub duration_secs: Option<i64>,
    pub time_offset_secs: Option<i64>,
    pub resource_guid: Option<String>,
}

#[frb(mirror(Transcript))]
pub struct _Transcript {
    pub segments: Vec<TranscriptSegment>,
}

#[frb(mirror(TranscriptSegment))]
pub struct _TranscriptSegment {
    pub begin_ms: i64,
    pub end_ms: i64,
    pub text: String,
}

#[frb(mirror(ClassSummary))]
pub struct _ClassSummary {
    pub summary: Option<String>,
    pub keywords: Vec<String>,
    pub qa: Vec<ClassQuestion>,
    pub chapters: Vec<ClassChapter>,
}

#[frb(mirror(ClassQuestion))]
pub struct _ClassQuestion {
    pub question: String,
    pub answer: String,
    pub start_ms: i64,
}

#[frb(mirror(ClassChapter))]
pub struct _ClassChapter {
    pub start_ms: i64,
    pub end_ms: i64,
    pub headline: String,
    pub summary: String,
}

#[frb(mirror(SlideTimeline))]
pub struct _SlideTimeline {
    pub slides: Vec<ClassSlide>,
}

#[frb(mirror(ClassSlide))]
pub struct _ClassSlide {
    pub offset_ms: i64,
    pub image_url: String,
    pub thumb_url: String,
}

#[frb(mirror(ClassroomSlideExportItem))]
pub struct _ClassroomSlideExportItem {
    pub index: u32,
    pub local_path: Option<String>,
    pub width: u32,
    pub height: u32,
    pub byte_len: i64,
    pub is_iclass_signin: bool,
    pub has_other_qr: bool,
    pub is_dark_blank: bool,
    pub duplicate_of_next: bool,
}

#[frb(mirror(ClassroomSlideExportPlan))]
pub struct _ClassroomSlideExportPlan {
    pub items: Vec<ClassroomSlideExportItem>,
    pub failed_count: u32,
}

#[frb(mirror(ClassroomSlidePdfReceipt))]
pub struct _ClassroomSlidePdfReceipt {
    pub page_count: u32,
    pub byte_len: i64,
}

#[frb(mirror(ClassroomSlideExportPhase))]
pub enum _ClassroomSlideExportPhase {
    Preparing,
    Downloading,
    Analyzing,
    GeneratingPdf,
    WritingPdf,
    Completed,
    Failed,
}

#[frb(mirror(ClassroomSlideExportProgress))]
pub struct _ClassroomSlideExportProgress {
    pub phase: ClassroomSlideExportPhase,
    pub completed: u32,
    pub total: u32,
}

#[frb(mirror(ClassroomNotesFormat))]
pub enum _ClassroomNotesFormat {
    Markdown,
    Text,
    Srt,
}

#[frb(mirror(ClassroomNotesExportOptions))]
pub struct _ClassroomNotesExportOptions {
    pub format: ClassroomNotesFormat,
    pub include_summary: bool,
    pub include_chapters: bool,
    pub include_transcript: bool,
    pub include_timestamps: bool,
}

#[frb(mirror(ClassroomNotesMetadata))]
pub struct _ClassroomNotesMetadata {
    pub course_title: String,
    pub session_title: String,
    pub start_secs: Option<i64>,
    pub end_secs: Option<i64>,
    pub room: Option<String>,
    pub lecturer: Option<String>,
}

#[frb(mirror(FormattedClassroomNotes))]
pub struct _FormattedClassroomNotes {
    pub content: String,
    pub suggested_filename: String,
    pub included_summary: bool,
    pub included_chapters: bool,
    pub included_transcript: bool,
    pub chapter_count: u32,
    pub qa_count: u32,
    pub transcript_segments: u32,
}

#[frb(mirror(BykcUserProfile))]
pub struct _BykcUserProfile {
    pub id: i64,
    pub employee_id: Option<String>,
    pub real_name: Option<String>,
    pub student_no: Option<String>,
    pub college_name: Option<String>,
}

#[frb(mirror(BykcCourseStatus))]
pub enum _BykcCourseStatus {
    Expired,
    Selected,
    Preview,
    Ended,
    Full,
    Available,
}

#[frb(mirror(BykcCourse))]
pub struct _BykcCourse {
    pub id: i64,
    pub course_name: String,
    pub course_position: Option<String>,
    pub course_teacher: Option<String>,
    pub course_start_date: Option<String>,
    pub course_end_date: Option<String>,
    pub course_select_start_date: Option<String>,
    pub course_select_end_date: Option<String>,
    pub course_cancel_end_date: Option<String>,
    pub course_max_count: Option<i32>,
    pub course_current_count: Option<i32>,
    pub status: BykcCourseStatus,
    pub selected: Option<bool>,
    pub select_eligibility: ActionEligibility,
    pub deselect_eligibility: ActionEligibility,
}

#[frb(mirror(BykcCourseCatalogItem))]
pub struct _BykcCourseCatalogItem {
    pub course: BykcCourse,
    pub category: Option<BykcCourseCategory>,
    pub sub_category: Option<BykcCourseSubCategory>,
    pub audience_campuses: Vec<String>,
    pub has_sign_points: bool,
}

#[frb(mirror(BykcCourseCatalogPage))]
pub struct _BykcCourseCatalogPage {
    pub complete: bool,
    pub content: Vec<BykcCourseCatalogItem>,
    pub total_elements: i32,
    pub total_pages: i32,
    pub size: i32,
    pub number: i32,
}

#[frb(mirror(BykcCourseAttendanceDisplay))]
pub struct _BykcCourseAttendanceDisplay {
    pub record_id: i64,
    pub course_id: i64,
    pub checkin: Option<i32>,
    pub pass: Option<i32>,
}

#[frb(mirror(BykcCourseCategory))]
pub enum _BykcCourseCategory {
    Boya,
    Unknown,
}

#[frb(mirror(BykcCourseSubCategory))]
pub enum _BykcCourseSubCategory {
    Moral,
    Aesthetic,
    Labor,
    SafetyHealth,
    Other,
    Unknown,
}

#[frb(mirror(BykcSignPoint))]
pub struct _BykcSignPoint {
    pub lat: f64,
    pub lng: f64,
    pub radius: f64,
}

#[frb(mirror(BykcSignConfig))]
pub struct _BykcSignConfig {
    pub sign_start_date: Option<String>,
    pub sign_end_date: Option<String>,
    pub sign_out_start_date: Option<String>,
    pub sign_out_end_date: Option<String>,
    pub sign_points: Vec<BykcSignPoint>,
}

#[frb(mirror(BykcCourseImage))]
pub struct _BykcCourseImage {
    pub bytes: Vec<u8>,
    pub content_type: String,
}

#[frb(mirror(BykcCourseFullDetail))]
pub struct _BykcCourseFullDetail {
    pub course: BykcCourseCatalogItem,
    pub course_contact: Option<String>,
    pub course_contact_mobile: Option<String>,
    pub organizer_college_name: Option<String>,
    pub description_plain_text: Option<String>,
    pub description_html: Option<String>,
    pub audience_colleges: Vec<String>,
    pub audience_terms: Vec<String>,
    pub audience_groups: Vec<String>,
    pub sign_config: Option<BykcSignConfig>,
    pub attendance: Option<BykcCourseAttendanceDisplay>,
}

#[frb(mirror(BykcChosenCourse))]
pub struct _BykcChosenCourse {
    pub id: i64,
    pub course_id: i64,
    pub course_name: String,
    pub course_position: Option<String>,
    pub course_teacher: Option<String>,
    pub course_start_date: Option<String>,
    pub course_end_date: Option<String>,
    pub select_date: Option<String>,
    pub course_cancel_end_date: Option<String>,
    pub category: Option<BykcCourseCategory>,
    pub sub_category: Option<BykcCourseSubCategory>,
    pub checkin: Option<i32>,
    pub score: Option<i32>,
    pub pass: Option<i32>,
    pub sign_eligibility: ActionEligibility,
    pub sign_out_eligibility: ActionEligibility,
    pub deselect_eligibility: ActionEligibility,
    pub sign_config: Option<BykcSignConfig>,
    pub course_sign_type: Option<i32>,
    pub homework: Option<String>,
    pub homework_attachment_name: Option<String>,
    pub homework_attachment_path: Option<String>,
    pub sign_info: Option<String>,
}

#[frb(mirror(BykcStatistic))]
pub struct _BykcStatistic {
    pub category_name: Option<String>,
    pub sub_category_name: Option<String>,
    pub required_count: Option<i32>,
    pub passed_count: Option<i32>,
    pub qualified: Option<bool>,
}

#[frb(mirror(BykcStatistics))]
pub struct _BykcStatistics {
    pub total_valid_count: Option<i32>,
    pub categories: Vec<BykcStatistic>,
}

#[frb(mirror(LibBookLibrary))]
pub struct _LibBookLibrary {
    pub id: String,
    pub name: String,
    pub free_num: i32,
    pub total_num: i32,
    pub storeys: Vec<LibBookStorey>,
}

#[frb(mirror(LibBookStorey))]
pub struct _LibBookStorey {
    pub id: String,
    pub name: String,
    pub free_num: i32,
    pub total_num: i32,
}

#[frb(mirror(LibBookArea))]
pub struct _LibBookArea {
    pub id: String,
    pub name: String,
    pub area_name: String,
    pub premises_id: String,
    pub storey_id: String,
    pub free_num: i32,
    pub total_num: i32,
}

#[frb(mirror(LibBookTimeSlot))]
pub struct _LibBookTimeSlot {
    pub id: String,
    pub start: String,
    pub end: String,
    pub label: String,
}

#[frb(mirror(LibBookDaySchedule))]
pub struct _LibBookDaySchedule {
    pub day: String,
    pub book_start: Option<String>,
    pub book_end: Option<String>,
    pub book_close: Option<String>,
    pub time_slots: Vec<LibBookTimeSlot>,
}

#[frb(mirror(LibBookAreaSchedule))]
pub struct _LibBookAreaSchedule {
    pub id: String,
    pub name: String,
    pub days: Vec<LibBookDaySchedule>,
}

#[frb(mirror(LibBookSeat))]
pub struct _LibBookSeat {
    pub id: String,
    pub name: String,
    pub no: String,
    pub status: Option<i32>,
    pub status_name: String,
    pub reserve_eligibility: ActionEligibility,
    pub reserve_target: Option<String>,
}

#[frb(mirror(LibBookBooking))]
pub struct _LibBookBooking {
    pub id: String,
    pub name_merge: String,
    pub area_name: String,
    pub seat_no: String,
    pub day: String,
    pub begin_time: String,
    pub end_time: String,
    pub status: Option<i32>,
    pub status_name: String,
    pub cancel_eligibility: ActionEligibility,
    pub cancel_target: Option<String>,
}

#[frb(mirror(LibBookBookingsPage))]
pub struct _LibBookBookingsPage {
    pub complete: bool,
    pub bookings: Vec<LibBookBooking>,
    pub page: i32,
    pub limit: i32,
    pub total: i32,
}

#[frb(mirror(YgdkSubmitTarget))]
pub struct _YgdkSubmitTarget {
    pub classify_id: i32,
    pub item_id: i32,
}

#[frb(mirror(YgdkItem))]
pub struct _YgdkItem {
    pub item_id: i32,
    pub name: String,
    pub kind: Option<i32>,
    pub sort: Option<i32>,
    pub submit_eligibility: ActionEligibility,
    pub submit_target: Option<YgdkSubmitTarget>,
}

#[frb(mirror(YgdkTermSummary))]
pub struct _YgdkTermSummary {
    pub term_id: Option<i32>,
    pub term_name: Option<String>,
    pub term_count: i32,
    pub term_count_unobserved: bool,
    pub term_target: Option<i32>,
    pub week_count: Option<i32>,
    pub week_target: Option<i32>,
    pub month_count: Option<i32>,
    pub month_target: Option<i32>,
    pub day_count: Option<i32>,
    pub good_count: Option<i32>,
}

#[frb(mirror(YgdkOverview))]
pub struct _YgdkOverview {
    pub complete: bool,
    pub retained_counts: bool,
    pub summary: YgdkTermSummary,
    pub classify_id: i32,
    pub classify_name: String,
    pub default_item_id: i32,
    pub default_item_name: String,
    pub items: Vec<YgdkItem>,
}

#[frb(mirror(YgdkRecord))]
pub struct _YgdkRecord {
    pub record_id: i32,
    pub item_id: Option<i32>,
    pub item_name: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
    pub place: Option<String>,
    pub images: Vec<String>,
    pub is_open: bool,
    pub state: Option<i32>,
    pub created_at: Option<String>,
    pub created_at_label: Option<String>,
}

#[frb(mirror(YgdkRecordsPage))]
pub struct _YgdkRecordsPage {
    pub content: Vec<YgdkRecord>,
    pub total: i32,
    pub page: i32,
    pub size: i32,
    pub has_more: bool,
}

#[frb(mirror(CgyyVenueSite))]
pub struct _CgyyVenueSite {
    pub id: i32,
    pub site_name: String,
    pub venue_name: String,
    pub campus_name: String,
    pub seat_count: Option<i32>,
    pub reservation_space_count: Option<i32>,
    pub site_telephone: Option<String>,
    pub open_start_date: Option<String>,
    pub open_end_date: Option<String>,
}

#[frb(mirror(CgyyPurposeSource))]
pub enum _CgyyPurposeSource {
    Upstream,
    StaticFallback,
}

#[frb(mirror(CgyyPurposeType))]
pub struct _CgyyPurposeType {
    pub key: i32,
    pub name: String,
}

#[frb(mirror(CgyyPurposeTypes))]
pub struct _CgyyPurposeTypes {
    pub items: Vec<CgyyPurposeType>,
    pub source: CgyyPurposeSource,
}

#[frb(mirror(CgyyTimeSlot))]
pub struct _CgyyTimeSlot {
    pub id: i32,
    pub begin_time: String,
    pub end_time: String,
    pub label: String,
}

#[frb(mirror(CgyySlotStatus))]
pub struct _CgyySlotStatus {
    pub time_id: i32,
    pub reservation_status: Option<i32>,
    pub reservation_eligibility: ActionEligibility,
    pub reservation_target: Option<CgyyReservationTarget>,
    pub start_date: Option<String>,
    pub end_date: Option<String>,
    pub trade_no: Option<String>,
    pub order_id: Option<i32>,
    pub use_num: Option<i32>,
    pub already_num: Option<i32>,
    pub take_up: Option<bool>,
    pub take_up_explain: Option<String>,
    pub admin_remark: Option<String>,
}

#[frb(mirror(CgyySpaceAvailability))]
pub struct _CgyySpaceAvailability {
    pub space_id: i32,
    pub space_name: String,
    pub venue_site_id: i32,
    pub venue_space_group_id: Option<i32>,
    pub slots: Vec<CgyySlotStatus>,
}

#[frb(mirror(CgyyDayInfo))]
pub struct _CgyyDayInfo {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub available_dates: Vec<String>,
    pub time_slots: Vec<CgyyTimeSlot>,
    pub spaces: Vec<CgyySpaceAvailability>,
    pub reservation_total_num: Option<i32>,
}

#[frb(mirror(CgyyReservationTarget))]
pub struct _CgyyReservationTarget {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub space_id: i32,
    pub time_id: i32,
    pub venue_space_group_id: Option<i32>,
    pub time_ordinal: i32,
}

#[frb(mirror(CgyyCancelOrderTarget))]
pub struct _CgyyCancelOrderTarget {
    pub order_id: i32,
}

#[frb(mirror(CgyyOrderState))]
pub enum _CgyyOrderState {
    Established,
    Pending,
    Rejected,
    Cancelled,
    Unknown,
}

#[frb(mirror(CgyyOrder))]
pub struct _CgyyOrder {
    pub id: i32,
    pub trade_no: Option<String>,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub reservation_date_detail: Option<String>,
    pub venue_space_name: Option<String>,
    pub campus_name: Option<String>,
    pub venue_name: Option<String>,
    pub site_name: Option<String>,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
    pub phone: Option<String>,
    pub order_status: Option<i32>,
    pub pay_status: Option<i32>,
    pub check_status: Option<i32>,
    pub theme: Option<String>,
    pub purpose_type: Option<i32>,
    pub purpose_type_name: Option<String>,
    pub joiner_num: Option<i32>,
    pub activity_content: Option<String>,
    pub joiners: Option<String>,
    pub check_content: Option<String>,
    pub handle_reason: Option<String>,
    pub remark: Option<String>,
    pub cancel_eligibility: ActionEligibility,
    pub cancel_target: Option<CgyyCancelOrderTarget>,
    pub cancelled_target: Option<CgyyCancelOrderTarget>,
}

#[frb(mirror(CgyyOrdersPage))]
pub struct _CgyyOrdersPage {
    pub complete: bool,
    pub content: Vec<CgyyOrder>,
    pub total_elements: i32,
    pub total_pages: i32,
    pub size: i32,
    pub number: i32,
}

#[frb(mirror(CgyyReservationSelection))]
pub struct _CgyyReservationSelection {
    pub space_id: i32,
    pub time_id: i32,
    pub venue_space_group_id: Option<i32>,
}

#[frb(mirror(CgyyReservationPreflight))]
pub struct _CgyyReservationPreflight {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub targets: Vec<CgyyReservationTarget>,
}

#[frb(mirror(CgyyReservationReceipt))]
pub struct _CgyyReservationReceipt {
    pub order_id: i32,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub order_status: Option<i32>,
}

#[frb(mirror(HangzhouCgyyReservationReceipt))]
pub struct _HangzhouCgyyReservationReceipt {
    pub order_id: i64,
    pub trade_no: String,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
}

#[frb(mirror(EvaluationSubmitTarget))]
pub struct _EvaluationSubmitTarget {
    pub rwid: String,
    pub wjid: String,
    pub kcdm: String,
    pub bpdm: Option<String>,
}

#[frb(mirror(EvaluationCourse))]
pub struct _EvaluationCourse {
    pub id: String,
    pub kcmc: String,
    pub bpmc: String,
    pub is_evaluated: bool,
    pub submit_eligibility: ActionEligibility,
    pub submit_target: Option<EvaluationSubmitTarget>,
}

#[frb(mirror(EvaluationProgress))]
pub struct _EvaluationProgress {
    pub total_courses: i32,
    pub evaluated_courses: i32,
    pub pending_courses: i32,
}

#[frb(mirror(EvaluationCoursesResponse))]
pub struct _EvaluationCoursesResponse {
    pub failed_scopes: Vec<String>,
    pub courses: Vec<EvaluationCourse>,
    pub progress: EvaluationProgress,
}

#[frb(mirror(EvaluationSubmitCoursesRequest))]
pub struct _EvaluationSubmitCoursesRequest {
    pub targets: Vec<EvaluationSubmitTarget>,
}

#[frb(mirror(EvaluationCourseOutcome))]
pub enum _EvaluationCourseOutcome {
    Success,
    Failure,
    OutcomeUnknown,
    Unattempted,
}

#[frb(mirror(EvaluationCourseResult))]
pub struct _EvaluationCourseResult {
    pub target: EvaluationSubmitTarget,
    pub course_name: String,
    pub outcome: EvaluationCourseOutcome,
    pub message: String,
}

#[frb(mirror(ScannedSigninQr))]
pub struct _ScannedSigninQr {
    pub course_id: String,
    pub timestamp: String,
}

#[frb(mirror(SigninActionResult))]
pub struct _SigninActionResult {
    pub code: i32,
    pub success: bool,
    pub message: String,
}

#[frb(mirror(FinanceIncome))]
pub struct _FinanceIncome {
    pub id: String,
    pub project: Option<String>,
    pub description: Option<String>,
    pub department: Option<String>,
    pub project_code: Option<String>,
    pub project_name: Option<String>,
    pub amount_cents: Option<i64>,
    pub tax_cents: Option<i64>,
    pub paid_cents: Option<i64>,
    pub tax_rate: Option<String>,
    pub recorded_date: Option<String>,
    pub year: Option<String>,
    pub month: Option<String>,
}

#[frb(mirror(FinanceIncomes))]
pub struct _FinanceIncomes {
    pub entries: Vec<FinanceIncome>,
    pub total: u32,
}

#[frb(mirror(FinanceReimbursementStatus))]
pub enum _FinanceReimbursementStatus {
    Success,
    Failed,
    Unknown,
}

#[frb(mirror(FinancePrivateReimbursement))]
pub struct _FinancePrivateReimbursement {
    pub id: String,
    pub voucher_date: Option<String>,
    pub voucher_number: Option<String>,
    pub entry_number: String,
    pub summary: Option<String>,
    pub balance_cents: Option<i64>,
    pub counterparty: Option<String>,
    pub counterparty_bank: Option<String>,
    pub status: FinanceReimbursementStatus,
    pub status_text: Option<String>,
}

#[frb(mirror(FinancePrivateReimbursements))]
pub struct _FinancePrivateReimbursements {
    pub entries: Vec<FinancePrivateReimbursement>,
    pub total: u32,
}

#[frb(mirror(DormitoryInfo))]
pub struct _DormitoryInfo {
    pub campus: String,
    pub area: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub bed: String,
    pub bed_code: String,
}

#[frb(mirror(MeterKind))]
pub enum _MeterKind {
    AirConditioning,
    Lighting,
}

#[frb(mirror(ElectricityMeter))]
pub struct _ElectricityMeter {
    pub id: i64,
    pub meter_no: String,
    pub kind: MeterKind,
    pub address: String,
    pub remaining_kwh: f64,
    pub unit_price_ten_thousandths: u32,
    pub reference_amount_cents: i64,
    pub reading_time: String,
}

#[frb(mirror(DormitorySnapshot))]
pub struct _DormitorySnapshot {
    pub dormitory: DormitoryInfo,
    pub meters: Vec<ElectricityMeter>,
    pub meter_notice: Option<String>,
}

#[frb(mirror(HealthCloudYear))]
pub struct _HealthCloudYear {
    pub year: u16,
    pub key: String,
}

#[frb(mirror(HealthCloudEvent))]
pub struct _HealthCloudEvent {
    pub name: String,
    pub result: Option<String>,
    pub score: Option<f64>,
    pub grade: Option<String>,
}

#[frb(mirror(HealthCloudReport))]
pub struct _HealthCloudReport {
    pub height_cm: Option<f64>,
    pub weight_kg: Option<f64>,
    pub lung_ml: Option<f64>,
    pub reach_cm: Option<f64>,
    pub events: Vec<HealthCloudEvent>,
}

#[frb(mirror(HealthCloudPage))]
pub struct _HealthCloudPage {
    pub years: Vec<HealthCloudYear>,
    pub selected_year: Option<String>,
    pub report: Option<HealthCloudReport>,
}

#[frb(mirror(IhomeScope))]
pub enum _IhomeScope {
    Public,
    Mine,
    Followed,
    Appraised,
}

#[frb(mirror(IhomeFilter))]
pub enum _IhomeFilter {
    All,
    Newest,
    Oldest,
    Replied,
    Unreplied,
    ReplyTime,
}

#[frb(mirror(IhomeReaction))]
pub enum _IhomeReaction {
    Follow,
    Support,
}

#[frb(mirror(IhomeQuery))]
pub struct _IhomeQuery {
    pub scope: IhomeScope,
    pub page: i32,
    pub limit: i32,
    pub keyword: String,
    pub filter: IhomeFilter,
    pub category_id: Option<i64>,
}

#[frb(mirror(IhomePage))]
pub struct _IhomePage {
    pub entries: Vec<IhomeEntry>,
    pub page: i32,
    pub last_page: i32,
    pub total: i32,
}

#[frb(mirror(IhomeEntry))]
pub struct _IhomeEntry {
    pub appeal: IhomeAppeal,
    pub evaluation: Option<IhomeEvaluation>,
}

#[frb(mirror(IhomeAppeal))]
pub struct _IhomeAppeal {
    pub id: i64,
    pub content: String,
    pub status: String,
    pub category: String,
    pub published_at: String,
    pub departments: Vec<String>,
    pub is_mine: bool,
    pub can_evaluate: bool,
    pub is_followed: Option<bool>,
    pub is_supported: Option<bool>,
    pub follow_count: Option<i32>,
    pub support_count: Option<i32>,
    pub replies: Vec<IhomeReply>,
    pub evaluations: Vec<IhomeEvaluation>,
    pub history: Vec<IhomeHistory>,
}

#[frb(mirror(IhomeReply))]
pub struct _IhomeReply {
    pub content: String,
    pub department: String,
    pub created_at: String,
}

#[frb(mirror(IhomeHistory))]
pub struct _IhomeHistory {
    pub content: String,
    pub created_at: String,
}

#[frb(mirror(IhomeEvaluation))]
pub struct _IhomeEvaluation {
    pub id: i64,
    pub department: String,
    pub speed: i32,
    pub satisfaction: i32,
    pub degree: i32,
    pub content: String,
    pub created_at: String,
}

#[frb(mirror(IhomeCategory))]
pub struct _IhomeCategory {
    pub id: i64,
    pub name: String,
    pub desc: String,
}

#[frb(mirror(IhomeConfig))]
pub struct _IhomeConfig {
    pub support_enabled: bool,
    pub support_label: String,
    pub appeal_title: String,
    pub appeal_prompt: String,
    pub open_to_users_enabled: bool,
    pub anonymous_enabled: bool,
    pub distribution_department: Option<String>,
    pub categories: Vec<IhomeCategory>,
}

#[frb(mirror(IhomeCreateAppealRequest))]
pub struct _IhomeCreateAppealRequest {
    pub category_id: i64,
    pub content: String,
    pub public_visible: bool,
    pub anonymous: bool,
}

#[frb(mirror(IhomePendingEvaluationDepartment))]
pub struct _IhomePendingEvaluationDepartment {
    pub code: String,
    pub name: String,
}

#[frb(mirror(IhomeSubmitEvaluationRequest))]
pub struct _IhomeSubmitEvaluationRequest {
    pub appeal_id: i64,
    pub department_code: String,
    pub speed: i32,
    pub satisfaction: i32,
    pub degree: i32,
    pub content: String,
}

#[frb(mirror(IhomeNotice))]
pub struct _IhomeNotice {
    pub id: i64,
    pub title: String,
    pub content: String,
    pub date: String,
}

#[frb(mirror(RepairKind))]
pub enum _RepairKind {
    Repair,
    Request,
}

#[frb(mirror(RepairListQuery))]
pub struct _RepairListQuery {
    pub kind: RepairKind,
    pub start: String,
    pub end: String,
}

#[frb(mirror(RepairField))]
pub struct _RepairField {
    pub label: String,
    pub value: String,
}

#[frb(mirror(RepairPhoto))]
pub struct _RepairPhoto {
    pub file_id: String,
    pub file_name: String,
}

#[frb(mirror(RepairReviewTarget))]
pub struct _RepairReviewTarget {
    pub kind: RepairKind,
    pub bill_no: String,
    pub client_code: String,
}

#[frb(mirror(RepairRecord))]
pub struct _RepairRecord {
    pub kind: RepairKind,
    pub bill_id: String,
    pub bill_no: String,
    pub status: String,
    pub fields: Vec<RepairField>,
    pub photos: Vec<RepairPhoto>,
    pub review_target: Option<RepairReviewTarget>,
    pub review_label: Option<String>,
}

#[frb(mirror(RepairPage))]
pub struct _RepairPage {
    pub kind: RepairKind,
    pub items: Vec<RepairRecord>,
}

#[frb(mirror(RepairProgress))]
pub struct _RepairProgress {
    pub stage: String,
    pub time: String,
    pub handler: String,
}

#[frb(mirror(RepairDetail))]
pub struct _RepairDetail {
    pub kind: RepairKind,
    pub bill_id: String,
    pub bill_no: String,
    pub fields: Vec<RepairField>,
    pub progress: Vec<RepairProgress>,
    pub photos: Vec<RepairPhoto>,
}

#[frb(mirror(RepairImage))]
pub struct _RepairImage {
    pub bytes: Vec<u8>,
    pub content_type: Option<String>,
}

#[frb(mirror(RepairOption))]
pub struct _RepairOption {
    pub id: String,
    pub name: String,
}

#[frb(mirror(RepairChoice))]
pub struct _RepairChoice {
    pub value: String,
    pub label: String,
}

#[frb(mirror(RepairRequestForm))]
pub struct _RepairRequestForm {
    pub request_types: Vec<RepairOption>,
    pub choices: Vec<RepairChoice>,
}

#[frb(mirror(RepairAppointmentForm))]
pub struct _RepairAppointmentForm {
    pub min_date: String,
    pub max_date: String,
}

#[frb(mirror(RepairScores))]
pub struct _RepairScores {
    pub attitude: u32,
    pub efficiency: u32,
    pub quality: u32,
}

#[frb(mirror(RepairReviewState))]
pub enum _RepairReviewState {
    Editable,
    ReadOnly,
}

#[frb(mirror(RepairReviewView))]
pub struct _RepairReviewView {
    pub target: RepairReviewTarget,
    pub state: RepairReviewState,
    pub scores: Option<RepairScores>,
    pub content: String,
}

#[frb(mirror(RepairCreateInput))]
pub struct _RepairCreateInput {
    pub kind: RepairKind,
    pub campus_id: String,
    pub community_id: String,
    pub building_id: String,
    pub room: String,
    pub request_type: Option<String>,
    pub option_value: Option<u32>,
    pub appointment_date: Option<String>,
    pub appointment_time: Option<String>,
    pub phone: String,
    pub unit: Option<String>,
    pub content: String,
    pub photos: Vec<RepairPhotoUpload>,
}

#[frb(mirror(RepairReviewInput))]
pub struct _RepairReviewInput {
    pub target: RepairReviewTarget,
    pub scores: RepairScores,
    pub content: String,
}

#[frb(mirror(RepairCreated))]
pub struct _RepairCreated {
    pub kind: RepairKind,
    pub record: RepairRecord,
}

#[frb(mirror(RepairPhotoUpload))]
pub struct _RepairPhotoUpload {
    pub bytes: Vec<u8>,
    pub file_name: String,
    pub mime_type: String,
}

#[frb(mirror(PrintDocument))]
pub struct _PrintDocument {
    pub id: String,
    pub name: String,
    pub date: String,
    pub time: String,
    pub bytes: Option<i64>,
    pub pages: Option<u32>,
    pub copies: Option<u32>,
    pub expired: bool,
}

#[frb(mirror(PrintStation))]
pub struct _PrintStation {
    pub name: String,
    pub group: Option<String>,
    pub state: String,
    pub papers: Vec<String>,
    pub capabilities: Vec<String>,
}

#[frb(mirror(PrintRecord))]
pub struct _PrintRecord {
    pub date: String,
    pub time: String,
    pub pages: u32,
    pub paper: Option<String>,
    pub free_cents: i64,
    pub card_cents: i64,
    pub other_cents: i64,
}

#[frb(mirror(PrintRecords))]
pub struct _PrintRecords {
    pub items: Vec<PrintRecord>,
    pub total_pages: u32,
}

#[frb(mirror(BhpanRootKind))]
pub enum _BhpanRootKind {
    All,
    Personal,
    Shared,
    Department,
    Group,
}

#[frb(mirror(BhpanItemKind))]
pub enum _BhpanItemKind {
    File,
    Folder,
}

#[frb(mirror(BhpanScope))]
pub enum _BhpanScope {
    Personal,
    ReceivedShare,
    Recycle,
}

#[frb(mirror(BhpanListRange))]
pub enum _BhpanListRange {
    Unknown,
    FirstHundred,
}

#[frb(mirror(BhpanPermission))]
pub enum _BhpanPermission {
    Create,
    Modify,
    Download,
    Preview,
    Display,
}

#[frb(mirror(BhpanItem))]
pub struct _BhpanItem {
    pub handle: String,
    pub name: String,
    pub kind: BhpanItemKind,
    pub scope: BhpanScope,
    pub rev: Option<String>,
    pub bytes: Option<i64>,
    pub created_at: Option<i64>,
    pub modified_at: Option<i64>,
}

#[frb(mirror(BhpanPage))]
pub struct _BhpanPage {
    pub items: Vec<BhpanItem>,
    pub range: BhpanListRange,
    pub route: ConnectionMode,
    pub fetched_at: i64,
}

#[frb(mirror(BhpanSize))]
pub struct _BhpanSize {
    pub folders: i64,
    pub files: i64,
    pub bytes: i64,
    pub recycle_bytes: Option<i64>,
}

#[frb(mirror(BhpanShare))]
pub struct _BhpanShare {
    pub handle: String,
    pub title: String,
    pub item_kind: Option<BhpanItemKind>,
    pub path: Option<String>,
    pub expires_at: String,
    pub created_at: Option<String>,
    pub password_required: bool,
    pub limited_times: i64,
    pub accessed_times: Option<i64>,
    pub permissions: Vec<BhpanPermission>,
    pub can_update: bool,
}

#[frb(mirror(BhpanShareDelivery))]
pub struct _BhpanShareDelivery {
    pub link: String,
    pub extract_code: Option<String>,
}

#[frb(mirror(BhpanWriteReceipt))]
pub struct _BhpanWriteReceipt {
    pub item: Option<BhpanItem>,
    pub share: Option<BhpanShare>,
}

#[frb(mirror(BhpanCapabilities))]
pub struct _BhpanCapabilities {
    pub direct_metadata: BhpanCapability,
    pub fast_upload: BhpanCapability,
    pub webvpn: BhpanCapability,
    pub object_transfer: BhpanCapability,
    pub conditional_replace: BhpanCapability,
    pub limitations: Vec<String>,
}

#[frb(mirror(BhpanCapability))]
pub enum _BhpanCapability {
    Available,
    Unverified,
    Unavailable,
}

#[frb(mirror(BhpanTransferPhase))]
pub enum _BhpanTransferPhase {
    Queued,
    HashingMini,
    HashingFull,
    Checking,
    AwaitingConfirmation,
    Submitting,
    Completed,
    Cancelled,
    Failed,
    OutcomeUnknown,
    Blocked,
    Uploading,
    Downloading,
    Finalizing,
}

#[frb(mirror(BhpanTransferProgress))]
pub struct _BhpanTransferProgress {
    pub phase: BhpanTransferPhase,
    pub bytes: i64,
    pub total: i64,
}

#[frb(mirror(BhpanDownloadPreparation))]
pub struct _BhpanDownloadPreparation {
    pub host: String,
    pub port: u16,
    pub method: String,
    pub header_names: Vec<String>,
    pub batch: bool,
    pub destination_verified: bool,
}

#[frb(mirror(BhpanDownloadReceipt))]
pub struct _BhpanDownloadReceipt {
    pub bytes: i64,
    pub batch: bool,
}

#[frb(mirror(GradeBaselineDegree))]
pub enum _GradeBaselineDegree {
    Undergraduate,
    Graduate,
}

#[frb(mirror(GradeScoreEntry))]
pub struct _GradeScoreEntry {
    pub key: String,
    pub course_name: Option<String>,
    pub course_code: Option<String>,
    pub score: Option<String>,
}

#[frb(mirror(SeededGradeBaseline))]
pub struct _SeededGradeBaseline {
    pub degree: GradeBaselineDegree,
    pub baseline: GradeScoreBaseline,
}

#[frb(mirror(GradeScoreBaseline))]
pub struct _GradeScoreBaseline {
    pub term_code: String,
    pub term_name: String,
    pub scores: Vec<GradeScoreEntry>,
}

#[frb(mirror(ChangedGradeScore))]
pub struct _ChangedGradeScore {
    pub course_name: String,
    pub old_score: Option<String>,
    pub new_score: Option<String>,
}

#[frb(mirror(GradeScoreNotice))]
pub struct _GradeScoreNotice {
    pub term_code: String,
    pub term_name: String,
    pub route: ConnectionMode,
    pub changes: Vec<ChangedGradeScore>,
}

#[frb(mirror(GradeComparison))]
pub struct _GradeComparison {
    pub baseline: GradeScoreBaseline,
    pub notice: Option<GradeScoreNotice>,
}

#[frb(mirror(ValueDomain))]
pub enum _ValueDomain {
    Preferences,
    PrivatePreferences,
    ImportedSchedules,
    SecretsVault,
    LocalOnly,
}

#[frb(mirror(ReminderSource))]
pub enum _ReminderSource {
    Schedule,
    Exam,
    Custom,
    Spoc,
    Judge,
    Bykc,
    BeijingCgyy,
    HangzhouCgyy,
    LibBookBookings,
    LibraryLoans,
    Ygdk,
}

#[frb(mirror(ReminderChannel))]
pub enum _ReminderChannel {
    ScheduleExam,
    AgendaDdl,
}

#[frb(mirror(Dialect))]
pub enum _Dialect {
    Auto,
    OpenAi,
    DeepSeek,
    Moonshot,
    OpenRouter,
    Ollama,
}

#[frb(mirror(ProtocolFamily))]
pub enum _ProtocolFamily {
    OpenAiChat,
    OpenAiResponses,
    Anthropic,
    Gemini,
}

#[frb(mirror(Support))]
pub enum _Support {
    Supported,
    Unsupported,
    Unknown,
}

#[frb(mirror(ProviderIssue))]
pub enum _ProviderIssue {
    Configuration,
    Authentication,
    Endpoint,
    Parameters,
    RateLimited,
    Transport,
    Unavailable,
    InvalidResponse,
    SensitiveInput,
    Cancelled,
}

#[frb(mirror(BykcSignRequest))]
pub struct _BykcSignRequest {
    pub course_id: i64,
    pub lat: Option<f64>,
    pub lng: Option<f64>,
    pub sign_type: i32,
}

#[frb(mirror(LibBookReserveRequest))]
pub struct _LibBookReserveRequest {
    pub area_id: String,
    pub seat_id: String,
    pub day: String,
    pub segment: String,
    pub start_time: String,
    pub end_time: String,
}

#[frb(mirror(LibBookCancelRequest))]
pub struct _LibBookCancelRequest {
    pub booking_id: String,
    pub page: i32,
    pub limit: i32,
}

#[frb(mirror(CgyyCancelOrderRequest))]
pub struct _CgyyCancelOrderRequest {
    pub order_id: i32,
}

#[frb(mirror(HangzhouCgyyCancelRequest))]
pub struct _HangzhouCgyyCancelRequest {
    pub order_id: i32,
    pub reason: String,
}

#[frb(mirror(YgdkPhotoUpload))]
pub struct _YgdkPhotoUpload {
    pub bytes: Vec<u8>,
    pub file_name: String,
    pub mime_type: String,
}

#[frb(mirror(YgdkClockinSubmitRequest))]
pub struct _YgdkClockinSubmitRequest {
    pub target: YgdkSubmitTarget,
    pub start_time: String,
    pub end_time: String,
    pub place: Option<String>,
    pub share_to_square: bool,
    pub photo: YgdkPhotoUpload,
}

#[frb(mirror(MailFolderKind))]
pub enum _MailFolderKind {
    Inbox,
    Sent,
    Drafts,
    Trash,
    Junk,
    Custom,
}

#[frb(mirror(MailFolder))]
pub struct _MailFolder {
    pub name: String,
    pub display_name: String,
    pub kind: MailFolderKind,
    pub unread_count: u32,
    pub total_count: u32,
}

#[frb(mirror(MailTarget))]
pub struct _MailTarget {
    pub folder: String,
    pub uid_validity: u32,
    pub uid: u32,
}

#[frb(mirror(MailAddress))]
pub struct _MailAddress {
    pub name: Option<String>,
    pub address: String,
}

#[frb(mirror(MailEnvelope))]
pub struct _MailEnvelope {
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

#[frb(mirror(MailInboxSnapshot))]
pub struct _MailInboxSnapshot {
    pub folder: String,
    pub uid_validity: u32,
    pub total_count: u32,
    pub unread_count: u32,
    pub items: Vec<MailEnvelope>,
    pub next_before_uid: Option<u32>,
}

#[frb(mirror(MailAttachmentMeta))]
pub struct _MailAttachmentMeta {
    pub index: u32,
    pub filename: String,
    pub content_type: String,
    pub size_bytes: u32,
    pub content_id: Option<String>,
    pub is_inline: bool,
}

#[frb(mirror(MailInlineAsset))]
pub struct _MailInlineAsset {
    pub content_id: String,
    pub content_type: String,
    pub bytes: Vec<u8>,
}

#[frb(mirror(MailDetail))]
pub struct _MailDetail {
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

#[frb(mirror(MailQuery))]
pub struct _MailQuery {
    pub folder: String,
    pub before_uid: Option<u32>,
    pub limit: u32,
    pub keyword: Option<String>,
}

#[frb(mirror(MailComposeAttachment))]
pub struct _MailComposeAttachment {
    pub filename: String,
    pub content_type: Option<String>,
    pub path: String,
}

#[frb(mirror(MailComposeRequest))]
pub struct _MailComposeRequest {
    pub from: Option<String>,
    pub from_name: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub subject: String,
    pub body: String,
    pub reply_to_target: Option<MailTarget>,
    pub reply_all: bool,
    pub attachments: Vec<MailComposeAttachment>,
}

#[frb(mirror(MailReplyTemplate))]
pub struct _MailReplyTemplate {
    pub suggested_from: Option<String>,
    pub to: Vec<String>,
    pub cc: Vec<String>,
    pub subject: String,
    pub in_reply_to: Option<String>,
    pub references: Vec<String>,
    pub quoted_header: String,
}

#[frb(mirror(MailSendStatus))]
pub enum _MailSendStatus {
    Sent,
    SentWithoutSavedCopy,
    SentCopyUncertain,
    OutcomeUnknown,
}

#[frb(mirror(MailSendOutcome))]
pub struct _MailSendOutcome {
    pub status: MailSendStatus,
    pub message_id: String,
}

#[frb(mirror(MailDraftSaved))]
pub struct _MailDraftSaved {
    pub folder: String,
}

#[frb(mirror(MailTrashStatus))]
pub enum _MailTrashStatus {
    Moved,
    FailedBeforeCopy,
    PartialOrUnknown,
}

#[frb(mirror(MailTrashOutcome))]
pub struct _MailTrashOutcome {
    pub status: MailTrashStatus,
}

#[frb(mirror(MailBindingStatus))]
pub struct _MailBindingStatus {
    pub aliases: Vec<String>,
    pub bound: bool,
    pub email: Option<String>,
    pub binding_epoch: i64,
}
