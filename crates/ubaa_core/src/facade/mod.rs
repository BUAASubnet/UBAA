//! CLI 与未来绑定层使用的稳定 facade。
mod auth;
mod required_recovery;
pub use crate::domain::{
    RequiredRecoveryControl, RequiredRecoveryInterruption, RequiredRecoveryOperation,
};
#[path = "auth/verified_identity.rs"]
mod verified_identity;
pub use verified_identity::VerifiedLoginIdentity;
mod agenda_sync;
pub mod bhpan;
pub mod cloud_print;
pub use crate::agenda::sync::{AgendaSyncError, AgendaSyncPhase};
#[path = "client/app_service.rs"]
pub mod app_service;
pub use crate::app_service::APP_SERVICE_SCHEMA_VERSION;
pub use agenda_sync::{AgendaSyncScope, AgendaSyncService};
mod client;
pub(crate) mod command_executor;
#[path = "client/operation_control.rs"]
pub(crate) mod operation_control;
pub use crate::domain::bhpan::{
    BhpanCapabilities, BhpanCapability, BhpanDownloadPreparation, BhpanDownloadReceipt,
    BhpanFileVersion, BhpanItem, BhpanItemKind, BhpanListRange, BhpanPage, BhpanPathLookup,
    BhpanPermission, BhpanPreparedWrite, BhpanRootKind, BhpanScope, BhpanShare, BhpanShareSettings,
    BhpanSize, BhpanTransferPhase, BhpanTransferProgress, BhpanVersionDownloadReceipt,
    BhpanVersionUploadOutcome, BhpanWriteIntent, BhpanWriteReceipt,
};
pub use operation_control::with_operation_control;
mod shared_account;
pub(crate) use shared_account::SharedAccountPermit;
pub use shared_account::{ClientCloseControl, SharedAccountGuard};
mod diagnostic;
pub use crate::ports::diagnostics::RawDiagnostics;
mod judge_refresh;
mod judge_scan;
#[path = "client/readonly.rs"]
mod readonly_client;
pub use judge_refresh::{
    JudgeDetailRefresh, JudgeDetailsRead, JudgeDetailsReadBatch, JudgeRefresh, JudgeRefreshBatch,
    JudgeRefreshOptions,
};
mod academic_cache;
mod bykc_cache;
mod cgyy_cache;
pub use bykc_cache::{BykcCacheQuery, BykcReadData};
pub use cgyy_cache::{CgyyCacheQuery, CgyyReadData, CgyyRefresh};
mod home_cache;
mod offline;
pub use academic_cache::AcademicQuery;
pub use home_cache::{
    HomeQuery, HomeReadData, HomeRefresh, SpocDetailScan, SpocDetailScanBatch, SpocScan,
    SpocScanBatch, SpocScanCancellation,
};
pub use judge_scan::{
    JudgeOnlineOptions, JudgeOnlineProgress, JudgeOnlineScan, JudgeScan, JudgeScanBatch,
    JudgeScanCancellation, JudgeScanKind,
};
pub(super) use offline::begin_refresh_async;
pub use offline::{CachedRefresh, OfflineCache, OfflineReadError, OfflineRefresh};
#[path = "read/health_cloud.rs"]
mod health_cloud;
#[path = "read/ihome.rs"]
mod ihome;
pub use crate::domain::{HealthCloudEvent, HealthCloudPage, HealthCloudReport, HealthCloudYear};
mod interactive_auth;
mod read;
pub use crate::domain::{
    IhomeAppeal, IhomeCategory, IhomeConfig, IhomeEntry, IhomeEvaluation, IhomeFilter,
    IhomeHistory, IhomeNotice, IhomePage, IhomeQuery, IhomeReaction, IhomeReply, IhomeScope,
};
mod routing;
#[path = "client/observation.rs"]
mod write_observation;
pub use write_observation::WriteBoundaryObservation;
#[cfg(feature = "test-contract")]
#[doc(hidden)]
pub mod testing;
mod types;
mod write;

pub use crate::domain::CgyyLockDisplay;
pub use crate::domain::{AccountScope, CampusArea, CampusPreference, StudentKind, detect_campus};
pub use crate::domain::{
    CampusAmount, CampusMetric, CampusMetrics, LibraryLoan, LibraryLoanRenewRequest,
    LibraryLoanRenewResult, LibraryLoanStatus, LibraryLoans, NetworkProductUsage, NetworkUsage,
    PortalProfile,
};
pub use crate::domain::{
    CaptchaAnswer, CaptchaChallenge, CaptchaFrame, InteractiveLoginCancellation,
    InteractiveLoginHandle, InteractiveLoginOutcome, InteractiveRouteResult, InteractiveRouteState,
};
pub use crate::events::{CoreEvent, CoreEventReceiver};
pub use crate::repository::{BootstrapSnapshot, HomeTodoPreviewItem};
pub use client::UbaaClient;
pub use diagnostic::RouteClient;
mod sensitive;
pub use sensitive::CgyyLockDisplayLease;
pub use types::{CallerPinned, Routed, RoutedError, RoutedResult};

// 逐项列出宿主稳定合同，避免新增领域实现时被通配重导出意外纳入公共 API。
pub use crate::domain::spoc_classroom::{
    ClassChapter, ClassQuestion, ClassSlide, ClassSummary, ClassroomCatalog, ClassroomPeriod,
    ClassroomSession, ClassroomSlideExportControl, ClassroomSlideExportItem,
    ClassroomSlideExportPhase, ClassroomSlideExportPlan, ClassroomSlideExportProgress,
    ClassroomSlidePdfReceipt, ClassroomStatus, PlaybackKind, PlaybackSource, SlideTimeline,
    Transcript, TranscriptSegment,
};
pub use crate::domain::{
    ActionEligibility, Assignment, AuthStatus, BykcActionResult, BykcChosenCourse, BykcCourse,
    BykcCourseAttendanceDisplay, BykcCourseCatalogItem, BykcCourseCatalogPage, BykcCourseCategory,
    BykcCourseFullDetail, BykcCoursePage, BykcCourseStatus, BykcCourseSubCategory, BykcSignConfig,
    BykcSignLocationRequirement, BykcSignPoint, BykcSignPreflight, BykcSignRequest, BykcStatistic,
    BykcStatistics, BykcUserProfile, CgyyCancelOrderPreflight, CgyyCancelOrderRequest,
    CgyyCancelOrderResult, CgyyCancelOrderTarget, CgyyDayInfo, CgyyLockCode, CgyyOrder,
    CgyyOrdersPage, CgyyPurposeSource, CgyyPurposeType, CgyyPurposeTypes, CgyyReservationPreflight,
    CgyyReservationReceipt, CgyyReservationResult, CgyyReservationSelection,
    CgyyReservationSubmitRequest, CgyyReservationTarget, CgyySlotStatus, CgyySpaceAvailability,
    CgyyTimeSlot, CgyyVenueSite, ClassroomInfo, ClassroomQuery, ConnectionMode, Course,
    CourseClass, DualLoginInput, DualLoginPreparation, EvaluationBatchResult, EvaluationCourse,
    EvaluationCourseOutcome, EvaluationCourseResult, EvaluationCoursesResponse, EvaluationProgress,
    EvaluationSubmitCoursesRequest, EvaluationSubmitPreflight, EvaluationSubmitTarget, Exam,
    ExamArrangement, FeatureResult, Grade, GradeData, GradeOverview, GradeStatistics,
    GradeTermStatistics, HangzhouCgyyCancelPreflight, HangzhouCgyyCancelRequest,
    HangzhouCgyyCancelResult, HangzhouCgyyCaptchaChallenge, HangzhouCgyyReservationReceipt,
    HangzhouCgyyReservationRequest, HangzhouCgyyUserInput, JudgeAssignmentDetail,
    JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics, JudgeProblem,
    JudgeSubmissionStatus, LibBookArea, LibBookAreaDetail, LibBookAreaSchedule, LibBookBooking,
    LibBookBookingsPage, LibBookCancelPreflight, LibBookCancelRequest, LibBookCancelResult,
    LibBookDaySchedule, LibBookLibrary, LibBookReservePreflight, LibBookReserveRequest,
    LibBookReserveResult, LibBookSeat, LibBookStorey, LibBookTimeSlot, LoginInput, LoginOutcome,
    LoginReadiness, ReadonlyFeature, RouteLoginResult, RouteLoginState, RoutePolicy, SafeError,
    ScannedSigninQr, SecretValue, SectionTime, SigninActionResult, SigninClass, SigninQr,
    SpocAssignmentDetail, SpocAssignmentSummary, SpocAssignments, SpocAssignmentsDiagnostics,
    SpocAttachment, SpocCourse, SpocCourseFile, SpocDownloadReceipt, SpocDownloadTarget,
    SpocSubmissionStatus, SpocSubmitAction, SpocSubmitReceipt, SpocSubmitSummary,
    SpocSubmittedFile, Term, TodayClass, UserInfoResponse, UserProfile, Week, WeeklySchedule,
    YgdkClockinSubmitRequest, YgdkClockinSubmitResult, YgdkItem, YgdkOverview, YgdkPhotoUpload,
    YgdkRecord, YgdkRecordsPage, YgdkSubmitPreflight, YgdkSubmitTarget, YgdkTermSummary,
};
pub use crate::error::{
    ErrorCode, ErrorDiagnostic, ErrorKind, InitializationFailure, Result, UbaaError,
};
pub use crate::features::spoc::submit::SpocPreparedSubmission;

// 这些类型是宿主可见的安全路线诊断投影；其余 connection 实现仍属于 Core 内部。
pub use crate::connection::control::{ClientNetworkChange, ClientNetworkControl};
pub use crate::connection::{NetworkState, RouteDiagnostic, RouteResolution};

// 独立本地仓库不获取 UbaaClient 网络锁；载荷白名单不包含学校写入资格。
pub use crate::cache::{
    CACHE_SCHEMA_VERSION, CacheClearReport, CacheCompleteness, CacheError, CacheInvalidation,
    CacheInvalidationReport, CacheKey, CacheLimits, CacheObservation, CachePayload,
    CachePublication, CacheQuery, CacheReadTicket, CacheRecord, CacheRecovery, CacheResult,
    CacheScope, CacheUsage, CachedBykcChosen, CachedBykcChosenCourse, CachedBykcCourse,
    CachedBykcCoursePage, CachedBykcSignDisplay, CachedBykcSignWindow, CachedBykcSupplement,
    CachedCampusItem, CachedCampusMetrics, CachedCgyyDayInfo, CachedCgyyOrder,
    CachedCgyyOrdersPage, CachedCgyySlotStatus, CachedCgyySpaceAvailability, CachedDisplayProfile,
    CachedEvaluationCourse, CachedEvaluationCourses, CachedGradeScoreBaseline,
    CachedGradeScoreEntry, CachedLibBookBooking, CachedLibBookBookingsPage, CachedLibBookSeat,
    CachedMaskedProfile, CachedSemesterSchedule, CachedSigninClass, CachedYgdkItem,
    CachedYgdkOverview, CachedYgdkRecord, CachedYgdkRecordsPage, CachedYgdkRecordsSelection,
    JudgeCourseReview, OfflineRepository, ReadFence, SubscopeFailure,
};

mod libbook_cache;
pub use libbook_cache::{LibBookCacheQuery, LibBookReadData, LibBookRefresh};

mod evaluation_cache;
pub use evaluation_cache::{
    EvaluationRefresh, EvaluationScan, EvaluationScanBatch, EvaluationScanCancellation,
};

mod ygdk_cache;
pub use ygdk_cache::YgdkRecordsRefresh;

mod finance;
pub use crate::domain::{FinanceIncome, FinanceIncomes};
mod profile_cache;

#[path = "campus/cache.rs"]
mod campus_cache;
pub use campus_cache::{CampusCacheQuery, CampusMetricsRead, CampusReadData, CampusRefresh};

mod schedule_import;
pub use schedule_import::{ScheduleImport, ScheduleImportBatch, ScheduleImportCancellation};

mod agenda;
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

pub use crate::agenda::{AgendaSyncAction, AgendaSyncReport, AgendaSyncStatus};

pub use write::PreparedSigninScan;
