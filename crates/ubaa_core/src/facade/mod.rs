//! CLI 与未来绑定层使用的稳定 facade。
pub(crate) mod mail;
pub use crate::domain::mail::{
    MailAddress, MailAttachmentMeta, MailBindingStatus, MailComposeAttachment, MailComposeRequest,
    MailDetail, MailDraftSaved, MailEnvelope, MailFolder, MailFolderKind, MailInboxSnapshot,
    MailInlineAsset, MailQuery, MailReplyTemplate, MailSendOutcome, MailSendStatus, MailTarget,
    MailTrashOutcome, MailTrashStatus,
};
mod auth;
pub use crate::repository::scanners::judge::JudgeScanOutcome;
pub use crate::repository::scanners::spoc::SpocScanOutcome;
#[path = "auth/verified_identity.rs"]
mod verified_identity;
pub use verified_identity::VerifiedLoginIdentity;
mod agenda_sync;
pub mod bhpan;
pub mod cloud_print;
pub use crate::agenda::sync::{AgendaSyncError, AgendaSyncPhase};
pub use cloud_print::{PrintDocument, PrintRecord, PrintRecords, PrintStation};
#[path = "client/app_service.rs"]
pub mod app_service;
pub use crate::app_service::APP_SERVICE_SCHEMA_VERSION;
pub use agenda_sync::{AgendaSyncScope, AgendaSyncService};
mod client;
pub(crate) mod command_executor;
#[path = "client/operation_control.rs"]
pub(crate) mod operation_control;
pub use crate::domain::bhpan::{
    BhpanCapabilities, BhpanCapability, BhpanDirAttribute, BhpanDownloadPreparation,
    BhpanDownloadReceipt, BhpanDupPolicy, BhpanFileRevision, BhpanFileVersion, BhpanItem,
    BhpanItemKind, BhpanListRange, BhpanPage, BhpanPathInfo, BhpanPathLookup, BhpanPermission,
    BhpanPreparedWrite, BhpanQuota, BhpanRecyclePage, BhpanRecycleRetention, BhpanRootKind,
    BhpanScope, BhpanSearchHit, BhpanSearchResult, BhpanShare, BhpanShareDelivery,
    BhpanShareSettings, BhpanSize, BhpanTransferPhase, BhpanTransferProgress,
    BhpanVersionDownloadReceipt, BhpanVersionUploadOutcome, BhpanWriteIntent, BhpanWriteReceipt,
};
pub use crate::domain::{
    UndergraduateGradeStatistics, buaa_numeric_gpa, combine_graduate_statistics,
    combine_undergraduate_statistics, summarize_undergraduate_grades,
};
pub use crate::routing::with_read_route;
pub use operation_control::{OperationControl, with_command_route_owner, with_operation_control};
mod account_fence;
mod read_recovery;
pub use crate::ports::diagnostics::RawDiagnostics;
pub use account_fence::{AccountFence, ClientCloseControl};
pub use read_recovery::{ReadAttempt, ReadFailure, RecoveryTarget, read_with_recovery};
mod offline;
#[path = "client/readonly.rs"]
mod readonly_client;
pub use offline::OfflineCache;
#[path = "read/dormitory.rs"]
mod dormitory;
#[path = "read/health_cloud.rs"]
mod health_cloud;
#[path = "read/ihome.rs"]
mod ihome;
pub use crate::domain::{
    DormitoryInfo, DormitorySnapshot, ElectricityMeter, ElectricityMeters, MeterKind,
};
pub use crate::domain::{HealthCloudEvent, HealthCloudPage, HealthCloudReport, HealthCloudYear};
pub use dormitory::DormitorySnapshotRead;
mod interactive_auth;
mod read;
mod repair;
pub use crate::domain::{
    IhomeAppeal, IhomeCategory, IhomeConfig, IhomeCreateAppealRequest, IhomeEntry, IhomeEvaluation,
    IhomeFilter, IhomeHistory, IhomeNotice, IhomePage, IhomePendingEvaluationDepartment,
    IhomeQuery, IhomeReaction, IhomeReply, IhomeScope, IhomeSubmitEvaluationRequest,
};
pub use crate::domain::{
    RepairAppointmentForm, RepairChoice, RepairCreateInput, RepairCreated, RepairDetail,
    RepairField, RepairImage, RepairKind, RepairListQuery, RepairOption, RepairPage, RepairPhoto,
    RepairPhotoUpload, RepairProgress, RepairRecord, RepairRequestForm, RepairReviewInput,
    RepairReviewState, RepairReviewTarget, RepairReviewView, RepairScores,
};
mod routing;
#[cfg(any(test, feature = "test-support"))]
#[doc(hidden)]
pub mod testing;
mod types;
mod write;
pub use crate::features::cgyy::{normalize_cgyy_submit_request, validate_hangzhou_cgyy_form};
pub use write::pending_targets_from_response;

pub use crate::domain::{AccountScope, CampusArea, CampusPreference, StudentKind, detect_campus};
pub use crate::domain::{
    CampusAmount, CampusMetric, CampusMetrics, LibraryLoan, LibraryLoanRenewRequest,
    LibraryLoanRenewResult, LibraryLoanStatus, LibraryLoans, LibraryRenewStatus,
    NetworkProductUsage, NetworkUsage, PortalProfile,
};
pub use crate::domain::{
    CaptchaAnswer, CaptchaChallenge, CaptchaFrame, InteractiveLoginCancellation,
    InteractiveLoginHandle, InteractiveLoginOutcome, InteractiveRouteResult, InteractiveRouteState,
};
pub use crate::domain::{CgyyLockDisplay, CgyyOrderState};
pub use crate::events::{CoreEvent, CoreEventReceiver};
pub use crate::repository::{BootstrapSnapshot, CachedTodaySchedule, CachedWeekSchedule};
pub use auth::PendingLogout;
pub use client::{ClientOptions, CredentialProvider, RuntimeMode, UbaaClient};
pub use read::webpage::{CampusWebpageOutcome, extract_html_redirect_url, is_campus_webpage_url};
mod sensitive;
pub use sensitive::{CgyyLockDisplayLease, contains_credentials_or_local_path};
pub use types::{CallerPinned, Routed, RoutedError, RoutedResult};

// 逐项列出宿主稳定合同，避免新增领域实现时被通配重导出意外纳入公共 API。
pub use crate::domain::spoc_classroom::{
    ClassChapter, ClassQuestion, ClassSlide, ClassSummary, ClassroomCatalog,
    ClassroomNotesExportOptions, ClassroomNotesFormat, ClassroomNotesMetadata, ClassroomPeriod,
    ClassroomSession, ClassroomSlideExportControl, ClassroomSlideExportItem,
    ClassroomSlideExportPhase, ClassroomSlideExportPlan, ClassroomSlideExportProgress,
    ClassroomSlidePdfReceipt, ClassroomStatus, FormattedClassroomNotes, PlaybackKind,
    PlaybackSource, SlideTimeline, Transcript, TranscriptSegment,
};
pub use crate::domain::{
    ActionEligibility, Assignment, AuthStatus, BykcActionResult, BykcChosenCourse, BykcCourse,
    BykcCourseAttendanceDisplay, BykcCourseCatalogItem, BykcCourseCatalogPage, BykcCourseCategory,
    BykcCourseFullDetail, BykcCourseImage, BykcCoursePage, BykcCourseStatus, BykcCourseSubCategory,
    BykcSignConfig, BykcSignLocationRequirement, BykcSignPoint, BykcSignPreflight, BykcSignRequest,
    BykcStatistic, BykcStatistics, BykcUserProfile, CgyyCancelOrderPreflight,
    CgyyCancelOrderRequest, CgyyCancelOrderResult, CgyyCancelOrderTarget, CgyyDayInfo,
    CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeSource, CgyyPurposeType, CgyyPurposeTypes,
    CgyyReservationPreflight, CgyyReservationReceipt, CgyyReservationResult,
    CgyyReservationSelection, CgyyReservationSubmitRequest, CgyyReservationTarget, CgyySlotStatus,
    CgyySpaceAvailability, CgyyTimeSlot, CgyyVenueSite, ClassroomCourseSession, ClassroomDetail,
    ClassroomInfo, ClassroomQuery, ConnectionMode, Course, CourseClass, DualLoginInput,
    EvaluationBatchResult, EvaluationCourse, EvaluationCourseOutcome, EvaluationCourseResult,
    EvaluationCoursesResponse, EvaluationProgress, EvaluationSubmitCoursesRequest,
    EvaluationSubmitPreflight, EvaluationSubmitTarget, Exam, ExamArrangement, FeatureResult, Grade,
    GradeData, GradeOverview, GradeStatistics, GradeTermStatistics, HangzhouCgyyCancelPreflight,
    HangzhouCgyyCancelRequest, HangzhouCgyyCancelResult, HangzhouCgyyCaptchaChallenge,
    HangzhouCgyyReservationReceipt, HangzhouCgyyReservationRequest, HangzhouCgyyUserInput,
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    JudgeProblem, JudgeSubmissionStatus, LibBookArea, LibBookAreaDetail, LibBookAreaSchedule,
    LibBookBooking, LibBookBookingsPage, LibBookCancelPreflight, LibBookCancelRequest,
    LibBookCancelResult, LibBookDaySchedule, LibBookLibrary, LibBookReservePreflight,
    LibBookReserveRequest, LibBookReserveResult, LibBookSeat, LibBookStorey, LibBookTimeSlot,
    LoginInput, LoginOutcome, LoginReadiness, ReadonlyFeature, RouteLoginResult, RouteLoginState,
    RoutePolicy, SafeError, ScannedSigninQr, SecretValue, SectionTime, SigninActionResult,
    SigninAttendanceCourses, SigninAttendanceRecord, SigninClass, SigninCourse,
    SigninCourseAttendance, SigninQr, SigninTerm, SpocAssignmentDetail, SpocAssignmentSummary,
    SpocAssignments, SpocAssignmentsDiagnostics, SpocAttachment, SpocCourse, SpocCourseFile,
    SpocDownloadReceipt, SpocDownloadTarget, SpocSubmissionStatus, SpocSubmitAction,
    SpocSubmitReceipt, SpocSubmittedFile, Term, TodayClass, UserInfoResponse, UserProfile, Week,
    WeeklySchedule, YgdkClockinSubmitRequest, YgdkClockinSubmitResult, YgdkItem, YgdkOverview,
    YgdkPhotoUpload, YgdkRecord, YgdkRecordsPage, YgdkSubmitPreflight, YgdkSubmitTarget,
    YgdkTermSummary,
};
pub use crate::error::{
    ErrorCode, ErrorDiagnostic, ErrorKind, InitializationFailure, Result, UbaaError,
};

// 这些类型是宿主可见的安全路线诊断投影；其余 connection 实现仍属于 Core 内部。
pub use crate::connection::control::ClientNetworkControl;
pub use crate::connection::{NetworkState, RouteDiagnostic, RouteResolution};

// 独立本地仓库不获取 UbaaClient 网络锁；载荷白名单不包含学校写入资格。
pub use crate::cache::{
    AccountKey, CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheInvalidation,
    CacheInvalidationReport, CacheLimits, CacheObservation, CachePayload, CachePublication,
    CacheQuery, CacheRecord, CacheResult, CacheScope, CacheUsage, CacheWriteMode, CachedBykcChosen,
    CachedBykcChosenCourse, CachedBykcSignWindow, CachedCampusItem, CachedCampusMetrics,
    CachedCgyyOrder, CachedCgyyOrdersPage, CachedDisplayProfile, CachedDormitoryMeter,
    CachedDormitoryMeters, CachedEvaluationCourse, CachedEvaluationCourses, CachedMaskedProfile,
    CachedMeterSource, CachedSemesterSchedule, CachedSigninClass, CachedYgdkItem,
    CachedYgdkOverview, CommitOutcome, DORMITORY_METERS_TTL_SECS, GradeBaselineDegree,
    GradeScoreBaseline, GradeScoreEntry, OfflineRepository, ReadFence, SubscopeFailure,
};

mod finance;
pub use crate::domain::{
    FinanceIncome, FinanceIncomes, FinancePrivateReimbursement, FinancePrivateReimbursements,
    FinanceReimbursementStatus,
};
pub use finance::{FinanceRead, FinanceReimbursementRead};

pub(crate) mod agenda;
pub use crate::agenda::{
    AgendaStore, SchoolAgendaContext, expand_agenda, project_school_agenda, teaching_week_rule,
};
pub use crate::domain::agenda::{
    AgendaContent, AgendaEditScope, AgendaEntry, AgendaEntryItem, AgendaItem, AgendaKind,
    AgendaNavigation, AgendaOccurrence, AgendaTime, AgendaTiming, SchoolAgendaItem,
    SchoolAgendaKey, SchoolAgendaOverlay, SchoolAgendaStatus, TeachingWeekPattern,
    TeachingWeekRule, YgdkAgendaSettings,
};
pub use agenda::{
    AgendaCacheObservation, AgendaQuery, AgendaQueryResult, AgendaSourceAvailability,
    AgendaSourceState,
};

pub use crate::agenda::{AgendaExportOptions, AgendaExportResult};
pub use crate::agenda::{HomeAgendaRead, project_home_agenda};
pub use agenda::AgendaCachedExportResult;

pub use crate::agenda::{
    AgendaSyncDocument, AgendaSyncItem, AgendaSyncOverlay, AgendaSyncSnapshot,
};
pub use crate::agenda::{AgendaSyncItemDeletion, AgendaSyncOverlayDeletion};

pub use crate::agenda::{AgendaSyncReport, AgendaSyncStatus};
pub use agenda_sync::AgendaSyncAction;

pub use write::PreparedSigninScan;

pub use crate::sync::{
    FolderCursor, RemoteCursor, SyncDomain, SyncDomainSummary, SyncEvent, SyncPhase, SyncStatus,
    SyncVersion,
};
pub mod cloud_sync;
pub use crate::sync::{
    KvSyncDocument, KvSyncValue, MergeOutcome, PreparedKvPublish, SyncKvEntry, UserDb,
};
pub use cloud_sync::{CloudSyncError, CloudSyncPresence};

pub use crate::sync::ValueDomain;
pub use offline::{ChangedGradeScore, GradeComparison, GradeScoreNotice};

pub use crate::features::dormitory::fetch_public_meter_reading;
pub use crate::ports::{HttpRequest, HttpResponse, HttpTransport, ReqwestTransport};
pub use agenda::reminders::{LocalReminderItem, ReminderChannel, ReminderSource, ReminderTarget};
