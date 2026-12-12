//! 命令读取与直连写入均直接通过当前 Core 执行，不再经过二阶段写意图包装。

use super::cache::project;
use async_trait::async_trait;
use ubaa_core::facade as core;
use ubaa_core::facade::{
    BykcActionResult, BykcChosenCourse, BykcCourse, BykcCoursePage, BykcSignRequest,
    BykcStatistics, BykcUserProfile, CgyyCancelOrderRequest, CgyyCancelOrderResult, CgyyDayInfo,
    CgyyLockCode, CgyyOrder, CgyyOrdersPage, CgyyPurposeType, CgyyReservationResult,
    CgyyReservationSubmitRequest, CgyyVenueSite, ClassroomQuery, EvaluationBatchResult,
    EvaluationCoursesResponse, EvaluationSubmitCoursesRequest, ExamArrangement, GradeData,
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    LibBookArea, LibBookAreaDetail, LibBookBookingsPage, LibBookCancelRequest, LibBookCancelResult,
    LibBookLibrary, LibBookReserveRequest, LibBookReserveResult, LibBookSeat, SigninActionResult,
    SigninClass, SpocAssignmentDetail, SpocAssignments, SpocAssignmentsDiagnostics, Term,
    TodayClass, UserProfile, Week, WeeklySchedule, YgdkClockinSubmitRequest,
    YgdkClockinSubmitResult, YgdkOverview, YgdkRecordsPage,
};
use ubaa_core::facade::{CampusMetrics, NetworkUsage, PortalProfile};
use ubaa_core::facade::{IhomeAppeal, IhomeConfig, IhomeNotice, IhomePage, IhomeQuery};
use ubaa_core::facade::{RoutedError, RoutedResult, UbaaClient};

use crate::api::client::{BridgeClient, BridgeError, BridgeErrorCode, BridgeErrorKind};
use ubaa_command::{RecoveryTarget, RoutedCliBackend};

pub(super) async fn recover_target(
    client: &UbaaClient,
    target: RecoveryTarget,
) -> RoutedResult<core::AuthStatus> {
    match target {
        RecoveryTarget::Bhpan => client.recover_bhpan_session().await,
        RecoveryTarget::User => client.recover_user_session().await,
        RecoveryTarget::Portal => {
            client
                .recover_required_session(core::ReadonlyFeature::Portal)
                .await
        }
        RecoveryTarget::Network => {
            client
                .recover_required_session(core::ReadonlyFeature::Network)
                .await
        }
        RecoveryTarget::Finance => {
            client
                .recover_required_session(core::ReadonlyFeature::Finance)
                .await
        }
        RecoveryTarget::Ihome => {
            client
                .recover_required_session(core::ReadonlyFeature::Ihome)
                .await
        }
        RecoveryTarget::Schedule => {
            client
                .recover_required_session(core::ReadonlyFeature::Schedule)
                .await
        }
        RecoveryTarget::Exam => {
            client
                .recover_required_session(core::ReadonlyFeature::Exam)
                .await
        }
        RecoveryTarget::Grades => {
            client
                .recover_required_session(core::ReadonlyFeature::Grades)
                .await
        }
        RecoveryTarget::Classroom => {
            client
                .recover_required_session(core::ReadonlyFeature::Classroom)
                .await
        }
        RecoveryTarget::Spoc => {
            client
                .recover_required_session(core::ReadonlyFeature::Spoc)
                .await
        }
        RecoveryTarget::Judge => {
            client
                .recover_required_session(core::ReadonlyFeature::Judge)
                .await
        }
        RecoveryTarget::Signin => {
            client
                .recover_required_session(core::ReadonlyFeature::Signin)
                .await
        }
        RecoveryTarget::LibBook => {
            client
                .recover_required_session(core::ReadonlyFeature::LibBook)
                .await
        }
        RecoveryTarget::Bykc => {
            client
                .recover_required_session(core::ReadonlyFeature::Bykc)
                .await
        }
        RecoveryTarget::Cgyy => {
            client
                .recover_required_session(core::ReadonlyFeature::Cgyy)
                .await
        }
        RecoveryTarget::Ygdk => {
            client
                .recover_required_session(core::ReadonlyFeature::Ygdk)
                .await
        }
        RecoveryTarget::Evaluation => {
            client
                .recover_required_session(core::ReadonlyFeature::Evaluation)
                .await
        }
    }
}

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
        B::OutcomeUnknown => C::OutcomeUnknown,
        B::BusinessUnavailable => C::BusinessUnavailable,
        B::Unsupported => C::Unsupported,
        B::BusinessRejected => C::BusinessRejected,
        B::UpstreamChanged => C::UpstreamChanged,
        B::ParseError => C::ParseError,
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

pub(super) fn internal_error(message: &'static str) -> core::UbaaError {
    core::UbaaError::new(
        core::ErrorCode::InternalError,
        core::ErrorKind::Internal,
        false,
        message,
    )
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

pub(crate) struct CommandBackend<'a> {
    pub(crate) command: Option<&'a super::BridgeCommand>,
    pub(crate) client: &'a BridgeClient,
    pub(crate) cache: Option<core::OfflineCache>,
}

mod bhpan;
mod routed;
