use super::models::{
    BridgeCloudSyncError, BridgeSyncDomain, BridgeSyncDomainSummary, BridgeSyncKvEntry,
    BridgeSyncPhase, BridgeSyncStatus,
};
use crate::api::client::{BridgeError, BridgeErrorCode};
use ubaa_core::{
    facade::{self as c, CacheError, CloudSyncError},
    sync::SyncRemoteError,
};

impl From<c::SyncDomainSummary> for BridgeSyncDomainSummary {
    fn from(v: c::SyncDomainSummary) -> Self {
        Self {
            domain: v.domain.into(),
            enabled: v.enabled,
            status: v.status.into(),
            last_synced_at: v.last_synced_at,
            pending_count: v.pending_count,
            stray_count: v.stray_count,
        }
    }
}
impl From<c::SyncKvEntry> for BridgeSyncKvEntry {
    fn from(v: c::SyncKvEntry) -> Self {
        Self {
            key: v.key,
            value_json: v.value_json,
            updated_at: v.version.updated_at,
            locally_modified: v.locally_modified,
        }
    }
}

impl std::fmt::Display for BridgeCloudSyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}
impl std::error::Error for BridgeCloudSyncError {}

impl From<BridgeError> for BridgeCloudSyncError {
    fn from(e: BridgeError) -> Self {
        use BridgeErrorCode as Code;
        let code = match e.code {
            Code::AuthenticationRequired => "authentication_required",
            Code::CaptchaRequired => "captcha_required",
            Code::InvalidCredentials => "invalid_credentials",
            Code::PasswordRiskConfirmationFailed => "password_risk_confirmation_failed",
            Code::PermissionDenied => "permission_denied",
            Code::NetworkError => "network_error",
            Code::Timeout => "timeout",
            Code::UpstreamUnavailable => "upstream_unavailable",
            Code::BusinessUnavailable => "business_unavailable",
            Code::BusinessRejected => "business_rejected",
            Code::UpstreamChanged => "upstream_changed",
            Code::ParseError => "parse_error",
            Code::InternalError => "internal_error",
            Code::ClientDisposed => "client_disposed",
            Code::OperationConflict => "operation_conflict",
            Code::Unsupported => "unsupported",
            Code::UpdateRequired => "update_required",
            Code::OutcomeUnknown => "outcome_unknown",
            Code::CacheIdentityMismatch => "cache_identity_mismatch",
            Code::InvalidInput => "invalid_input",
        };
        let outcome_unknown = e.code == Code::OutcomeUnknown;
        Self {
            code: code.into(),
            message: e.message,
            retryable: e.retryable && !outcome_unknown,
            outcome_unknown,
            auth_required: matches!(
                e.code,
                Code::AuthenticationRequired
                    | Code::CaptchaRequired
                    | Code::InvalidCredentials
                    | Code::PasswordRiskConfirmationFailed
            ),
            vault_ids: vec![],
        }
    }
}
impl From<CacheError> for BridgeCloudSyncError {
    fn from(e: CacheError) -> Self {
        CloudSyncError::Local(e).into()
    }
}
impl From<CloudSyncError> for BridgeCloudSyncError {
    fn from(e: CloudSyncError) -> Self {
        use CloudSyncError as Error;
        let code = match &e {
            Error::Local(local) => match local {
                CacheError::Unavailable => "local_unavailable",
                CacheError::Busy => "busy",
                CacheError::InvalidInput => "invalid_input",
                CacheError::Corrupt => "corrupt",
                CacheError::UnsupportedVersion => "unsupported_version",
                CacheError::Inactive => "inactive",
                CacheError::Superseded => "superseded",
                CacheError::Capacity => "capacity",
            },
            Error::Remote(SyncRemoteError::Core(remote)) => {
                return BridgeError::from_core(remote.clone(), None).into();
            }
            Error::Remote(SyncRemoteError::VersionConflict) | Error::Conflict => "version_conflict",
            Error::Remote(SyncRemoteError::ObjectIncomplete) => "object_incomplete",
            Error::Crypto => "crypto",
            Error::VaultAlreadyExists => "vault_already_exists",
            Error::VaultNotFound => "vault_not_found",
            Error::VaultForked(_) => "vault_forked",
            Error::Disabled => "disabled",
            Error::OutcomeUnknown => "outcome_unknown",
        };
        Self {
            code: code.into(),
            message: e.to_string(),
            retryable: matches!(e, Error::Local(CacheError::Busy | CacheError::Unavailable)),
            outcome_unknown: e == Error::OutcomeUnknown,
            auth_required: false,
            vault_ids: match e {
                Error::VaultForked(ids) => ids.into_iter().map(|id| id.to_string()).collect(),
                _ => vec![],
            },
        }
    }
}
impl From<c::SyncDomain> for BridgeSyncDomain {
    fn from(value: c::SyncDomain) -> Self {
        match value {
            c::SyncDomain::Agenda => Self::Agenda,
            c::SyncDomain::Preferences => Self::Preferences,
            c::SyncDomain::AiMemory => Self::AiMemory,
            c::SyncDomain::AiHistory => Self::AiHistory,
            c::SyncDomain::PrivatePreferences => Self::PrivatePreferences,
            c::SyncDomain::ImportedSchedules => Self::ImportedSchedules,
            c::SyncDomain::SecretsVault => Self::SecretsVault,
        }
    }
}
impl From<BridgeSyncDomain> for c::SyncDomain {
    fn from(value: BridgeSyncDomain) -> Self {
        match value {
            BridgeSyncDomain::Agenda => Self::Agenda,
            BridgeSyncDomain::Preferences => Self::Preferences,
            BridgeSyncDomain::AiMemory => Self::AiMemory,
            BridgeSyncDomain::AiHistory => Self::AiHistory,
            BridgeSyncDomain::PrivatePreferences => Self::PrivatePreferences,
            BridgeSyncDomain::ImportedSchedules => Self::ImportedSchedules,
            BridgeSyncDomain::SecretsVault => Self::SecretsVault,
        }
    }
}
impl From<c::SyncStatus> for BridgeSyncStatus {
    fn from(value: c::SyncStatus) -> Self {
        match value {
            c::SyncStatus::UpToDate => Self::UpToDate,
            c::SyncStatus::Pending => Self::Pending,
            c::SyncStatus::NeedsCreation => Self::NeedsCreation,
            c::SyncStatus::LocationUnknown => Self::LocationUnknown,
            c::SyncStatus::Unverified => Self::Unverified,
            c::SyncStatus::Failed => Self::Failed,
            c::SyncStatus::Conflict => Self::Conflict,
            c::SyncStatus::OutcomeUnknown => Self::OutcomeUnknown,
        }
    }
}
impl From<c::SyncPhase> for BridgeSyncPhase {
    fn from(value: c::SyncPhase) -> Self {
        match value {
            c::SyncPhase::Idle => Self::Idle,
            c::SyncPhase::Connecting => Self::Connecting,
            c::SyncPhase::Locating => Self::Locating,
            c::SyncPhase::CreatingDirectory => Self::CreatingDirectory,
            c::SyncPhase::Downloading => Self::Downloading,
            c::SyncPhase::Uploading => Self::Uploading,
            c::SyncPhase::Verifying => Self::Verifying,
        }
    }
}
