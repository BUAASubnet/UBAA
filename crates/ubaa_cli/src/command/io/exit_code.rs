//! CLI 进程退出码及错误到退出策略的映射。

use ubaa_core::facade::ErrorCode;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(i32)]
pub(crate) enum ExitCode {
    InvalidInput = 2,
    Authentication = 3,
    Network = 5,
    Upstream = 6,
    Internal = 7,
    UpdateRequired = 8,
}

pub(crate) const fn exit_code(code: ErrorCode) -> ExitCode {
    match code {
        ErrorCode::InvalidInput => ExitCode::InvalidInput,
        ErrorCode::AuthenticationRequired
        | ErrorCode::InvalidCredentials
        | ErrorCode::PasswordRiskConfirmationFailed
        | ErrorCode::PermissionDenied => ExitCode::Authentication,
        ErrorCode::NetworkError
        | ErrorCode::Timeout
        | ErrorCode::UpstreamUnavailable
        | ErrorCode::BusinessUnavailable
        | ErrorCode::OutcomeUnknown => ExitCode::Network,
        ErrorCode::Unsupported
        | ErrorCode::BusinessRejected
        | ErrorCode::UpstreamChanged
        | ErrorCode::ParseError => ExitCode::Upstream,
        ErrorCode::InternalError => ExitCode::Internal,
        ErrorCode::UpdateRequired => ExitCode::UpdateRequired,
    }
}
