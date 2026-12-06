//! 命令读取与直连写入均直接通过当前 Core 执行，不再经过二阶段写意图包装。

use super::cache::project;
use async_trait::async_trait;
use ubaa_core::facade as core;
use ubaa_core::facade::{
    BykcActionResult, BykcChosenCourse, BykcCourse, BykcCoursePage, BykcSignRequest,
    BykcStatistics, BykcUserProfile, CgyyCancelOrderRequest, CgyyCancelOrderResult, CgyyDayInfo,
    CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeType, CgyyReservationResult,
    CgyyReservationSubmitRequest, CgyyVenueSite, ClassroomQuery, ConnectionMode,
    EvaluationBatchResult, EvaluationCoursesResponse, EvaluationSubmitCoursesRequest,
    ExamArrangement, GradeData, JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary,
    JudgeAssignmentsDiagnostics, LibBookArea, LibBookAreaDetail, LibBookBookingsPage,
    LibBookCancelRequest, LibBookCancelResult, LibBookLibrary, LibBookReserveRequest,
    LibBookReserveResult, LibBookSeat, SigninActionResult, SigninClass, SpocAssignmentDetail,
    SpocAssignments, SpocAssignmentsDiagnostics, Term, TodayClass, UserProfile, Week,
    WeeklySchedule, YgdkClockinSubmitRequest, YgdkClockinSubmitResult, YgdkOverview,
    YgdkRecordsPage,
};
use ubaa_core::facade::{CampusMetrics, NetworkUsage, PortalProfile};
use ubaa_core::facade::{IhomeAppeal, IhomeConfig, IhomeNotice, IhomePage, IhomeQuery};
use ubaa_core::facade::{Result, RoutedError, RoutedResult, UbaaClient};

use crate::api::client::{BridgeClient, BridgeError, BridgeErrorCode, BridgeErrorKind};
use ubaa_command::RoutedCliBackend;

fn core_error_code(code: BridgeErrorCode) -> ubaa_core::facade::ErrorCode {
    use BridgeErrorCode as B;
    use ubaa_core::facade::ErrorCode as C;
    match code {
        B::InvalidInput => C::InvalidInput,
        B::AuthenticationRequired | B::CaptchaRequired => C::AuthenticationRequired,
        B::InvalidCredentials => C::InvalidCredentials,
        B::PasswordRiskConfirmationFailed => C::PasswordRiskConfirmationFailed,
        B::PermissionDenied | B::CacheIdentityMismatch => C::PermissionDenied,
        B::NetworkError => C::NetworkError,
        B::Timeout => C::Timeout,
        B::UpstreamUnavailable => C::UpstreamUnavailable,
        B::BusinessUnavailable => C::BusinessUnavailable,
        B::Unsupported => C::Unsupported,
        B::BusinessRejected => C::BusinessRejected,
        B::UpstreamChanged => C::UpstreamChanged,
        B::ParseError => C::ParseError,
        B::OutcomeUnknown => C::OutcomeUnknown,
        B::UpdateRequired => C::UpdateRequired,
        B::InternalError | B::OperationConflict | B::ClientDisposed => C::InternalError,
    }
}

fn core_error_kind(kind: BridgeErrorKind) -> ubaa_core::facade::ErrorKind {
    use BridgeErrorKind as B;
    use ubaa_core::facade::ErrorKind as C;
    match kind {
        B::Input => C::Input,
        B::Authentication => C::Authentication,
        B::Network => C::Network,
        B::Upstream => C::Upstream,
        B::Parse => C::Parse,
        B::Internal => C::Internal,
    }
}

pub(crate) fn routed_bridge_error(error: BridgeError) -> RoutedError {
    RoutedError {
        error: ubaa_core::facade::UbaaError::new(
            core_error_code(error.code),
            core_error_kind(error.kind),
            error.retryable,
            error.message,
        ),
        resolution: None,
    }
}

pub(crate) fn internal_error(message: &str) -> ubaa_core::facade::UbaaError {
    ubaa_core::facade::UbaaError::new(
        ubaa_core::facade::ErrorCode::InternalError,
        ubaa_core::facade::ErrorKind::Internal,
        false,
        message,
    )
}

pub(crate) struct CommandBackend<'a> {
    pub(crate) command: Option<&'a super::BridgeCommand>,
    pub(crate) client: &'a BridgeClient,
    pub(crate) cache: Option<&'a core::OfflineCache>,
}

mod bhpan;
mod routed;
