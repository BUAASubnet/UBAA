use crate::session::Error as SessionError;
use schemars::JsonSchema;
use serde::Serialize;
use ubaa_core::facade::{
    AgendaSyncError, CacheError, ErrorCode, ErrorKind, RoutedError, UbaaError,
    app_service::AppServiceError,
};

#[derive(Clone, Debug, Serialize, JsonSchema)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "接口分别表达可重试性、结果未知、登录要求与过期状态"
)]
pub struct OpError {
    #[serde(skip)]
    pub(crate) route: Option<ubaa_core::facade::ConnectionMode>,
    pub code: String,
    pub kind: String,
    pub message: String,
    pub retryable: bool,
    pub outcome_unknown: bool,
    pub auth_required: bool,
    pub stale: bool,
    pub exit_code: i32,
}

impl OpError {
    #[must_use]
    pub fn invalid(message: &str) -> Self {
        UbaaError::invalid_input(message).into()
    }
    #[must_use]
    pub fn internal(message: &str) -> Self {
        UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            message,
        )
        .into()
    }
    #[must_use]
    pub fn stale(message: &str) -> Self {
        Self {
            code: "stale".into(),
            stale: true,
            ..Self::invalid(message)
        }
    }
    pub(super) fn no_retry(mut self) -> Self {
        self.retryable = false;
        self
    }
}

fn name(value: impl Serialize) -> String {
    serde_json::json!(value)
        .as_str()
        .unwrap_or_default()
        .to_owned()
}

impl From<UbaaError> for OpError {
    fn from(error: UbaaError) -> Self {
        let stale = error.is_session_conflict() || error.is_shared_account_conflict();
        let outcome_unknown = error.code == ErrorCode::OutcomeUnknown;
        let auth_required = error.code == ErrorCode::AuthenticationRequired;
        Self {
            route: None,
            code: match error.code {
                ErrorCode::InvalidInput => "invalid_params".into(),
                ErrorCode::AuthenticationRequired if stale => "stale".into(),
                ErrorCode::AuthenticationRequired => "auth_required".into(),
                code => name(code),
            },
            kind: name(error.kind),
            message: error.message,
            retryable: error.retryable && !outcome_unknown && !stale,
            outcome_unknown,
            auth_required,
            stale,
            exit_code: crate::command::exit_code(error.code) as i32,
        }
    }
}
impl From<RoutedError> for OpError {
    fn from(error: RoutedError) -> Self {
        Self {
            route: error.resolution.map(|r| r.mode),
            ..error.error.into()
        }
    }
}
impl From<CacheError> for OpError {
    fn from(error: CacheError) -> Self {
        let message = error.to_string();
        let code = match error {
            CacheError::InvalidInput => return Self::invalid(&message),
            CacheError::Inactive | CacheError::Superseded => {
                return Self {
                    exit_code: 3,
                    auth_required: true,
                    ..Self::stale(&message)
                };
            }
            CacheError::Unavailable => "cache_unavailable",
            CacheError::Busy => "cache_busy",
            CacheError::Corrupt => "cache_corrupt",
            CacheError::UnsupportedVersion => "cache_unsupported_version",
            CacheError::Capacity => "cache_capacity",
        };
        Self {
            code: code.into(),
            retryable: error == CacheError::Busy,
            ..Self::internal(&message)
        }
    }
}
impl From<AgendaSyncError> for OpError {
    fn from(error: AgendaSyncError) -> Self {
        match error {
            AgendaSyncError::Remote(e) => Self::from(e),
            AgendaSyncError::Local(e) => Self::from(e),
        }
        .no_retry()
    }
}
impl From<SessionError> for OpError {
    fn from(error: SessionError) -> Self {
        match error {
            SessionError::Client(e) => e.into(),
            SessionError::Cache(e) => e.into(),
            SessionError::Conflict => Self {
                exit_code: 3,
                auth_required: true,
                ..Self::stale("账号会话已变化")
            },
            SessionError::Material => Self::internal("本机账号材料不可用"),
            SessionError::MissingKey => Self::internal("本机缓存密钥缺失"),
            SessionError::MissingCache => Self::internal("本机学校缓存缺失"),
        }
    }
}
impl From<AppServiceError> for OpError {
    fn from(error: AppServiceError) -> Self {
        if error == AppServiceError::InvalidPayload {
            Self::invalid(&error.to_string())
        } else {
            Self::internal(&error.to_string())
        }
    }
}

impl From<crate::command::StopReason> for OpError {
    fn from(reason: crate::command::StopReason) -> Self {
        match reason {
            crate::command::StopReason::Deadline => UbaaError::new(
                ErrorCode::Timeout,
                ErrorKind::Network,
                false,
                reason.message(),
            )
            .into(),
            crate::command::StopReason::Cancelled => Self {
                code: "cancelled".into(),
                ..Self::internal(reason.message())
            },
        }
    }
}

impl From<ubaa_core::facade::CloudSyncError> for OpError {
    fn from(error: ubaa_core::facade::CloudSyncError) -> Self {
        use ubaa_core::{facade::CloudSyncError as Sync, sync::SyncRemoteError};
        match error {
            Sync::Local(e) => e.into(),
            Sync::Remote(SyncRemoteError::Core(e)) => e.into(),
            Sync::OutcomeUnknown => {
                UbaaError::outcome_unknown("同步发布结果未知，请先拉取核对").into()
            }
            _ => Self::invalid(&error.to_string()),
        }
    }
}
