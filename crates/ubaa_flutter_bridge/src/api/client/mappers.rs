use crate::api::mirrors::ConnectionMode;
use std::fmt;
use ubaa_core::facade::{
    BootstrapSnapshot, ErrorCode, ErrorKind, LoginOutcome, RouteLoginResult, RouteResolution,
    SafeError, UserProfile,
};

use super::{
    BridgeBootstrapSnapshot, BridgeError, BridgeErrorCode, BridgeErrorKind, BridgeEvent,
    BridgeEventKind, BridgeLoginOutcome, BridgeRouteDecision, BridgeRouteLoginResult,
    BridgeSafeError,
};

impl fmt::Debug for BridgeError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("BridgeError")
            .field("code", &self.code)
            .field("kind", &self.kind)
            .field("retryable", &self.retryable)
            .field("resolved_route", &self.resolved_route)
            .finish_non_exhaustive()
    }
}

impl fmt::Display for BridgeError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        if self.code == BridgeErrorCode::BusinessRejected
            && self
                .diagnostic_json
                .as_deref()
                .and_then(ubaa_core::facade::ErrorDiagnostic::from_json)
                .is_some_and(|diagnostic| {
                    diagnostic.reason.as_deref() == Some("library_renew_rejected_with_message")
                })
        {
            return formatter.write_str("学校未接受本次续借，请刷新后查看借阅记录");
        }
        self.message.fmt(formatter)
    }
}

impl std::error::Error for BridgeError {}

impl From<ErrorCode> for BridgeErrorCode {
    fn from(code: ErrorCode) -> Self {
        match code {
            ErrorCode::InvalidInput => Self::InvalidInput,
            ErrorCode::AuthenticationRequired => Self::AuthenticationRequired,
            ErrorCode::InvalidCredentials => Self::InvalidCredentials,
            ErrorCode::PasswordRiskConfirmationFailed => Self::PasswordRiskConfirmationFailed,
            ErrorCode::PermissionDenied => Self::PermissionDenied,
            ErrorCode::NetworkError => Self::NetworkError,
            ErrorCode::Timeout => Self::Timeout,
            ErrorCode::UpstreamUnavailable => Self::UpstreamUnavailable,
            ErrorCode::OutcomeUnknown => Self::OutcomeUnknown,
            ErrorCode::BusinessUnavailable => Self::BusinessUnavailable,
            ErrorCode::BusinessRejected => Self::BusinessRejected,
            ErrorCode::Unsupported => Self::Unsupported,
            ErrorCode::UpdateRequired => Self::UpdateRequired,
            ErrorCode::UpstreamChanged => Self::UpstreamChanged,
            ErrorCode::ParseError => Self::ParseError,
            ErrorCode::InternalError => Self::InternalError,
        }
    }
}

impl From<ErrorKind> for BridgeErrorKind {
    fn from(kind: ErrorKind) -> Self {
        match kind {
            ErrorKind::Input => Self::Input,
            ErrorKind::Authentication => Self::Authentication,
            ErrorKind::Network => Self::Network,
            ErrorKind::Upstream => Self::Upstream,
            ErrorKind::Parse => Self::Parse,
            ErrorKind::Internal => Self::Internal,
        }
    }
}

impl BridgeEvent {
    pub(crate) fn resource_updated(
        resource: String,
        scope_key: Option<String>,
        mutation_seq: u64,
        batch_final: bool,
    ) -> Self {
        Self {
            kind: BridgeEventKind::ResourceUpdated,
            resource: Some(resource),
            scope_key,
            mutation_seq: Some(i64::try_from(mutation_seq).unwrap_or(i64::MAX)),
            batch_final: Some(batch_final),
            request_id: None,
            reason: None,
            route: None,
            authenticated: None,
            schedule_import: None,
        }
    }

    pub(crate) fn request_l0b_credential(request_id: String) -> Self {
        Self {
            kind: BridgeEventKind::RequestL0bCredential,
            resource: None,
            scope_key: None,
            mutation_seq: None,
            batch_final: None,
            request_id: Some(request_id),
            reason: None,
            route: None,
            authenticated: None,
            schedule_import: None,
        }
    }

    pub(crate) fn auth_needs_interaction(reason: Option<String>) -> Self {
        Self {
            kind: BridgeEventKind::AuthNeedsInteraction,
            resource: None,
            scope_key: None,
            mutation_seq: None,
            batch_final: None,
            request_id: None,
            reason,
            route: None,
            authenticated: None,
            schedule_import: None,
        }
    }

    pub(crate) fn session_changed(route: Option<ConnectionMode>, authenticated: bool) -> Self {
        Self {
            kind: BridgeEventKind::SessionChanged,
            resource: None,
            scope_key: None,
            mutation_seq: None,
            batch_final: None,
            request_id: None,
            reason: None,
            route,
            authenticated: Some(authenticated),
            schedule_import: None,
        }
    }

    pub(crate) fn account_invalidated(reason: String) -> Self {
        Self {
            kind: BridgeEventKind::AccountInvalidated,
            resource: None,
            scope_key: None,
            mutation_seq: None,
            batch_final: None,
            request_id: None,
            reason: Some(reason),
            route: None,
            authenticated: None,
            schedule_import: None,
        }
    }
}

#[track_caller]
pub(crate) fn panic_error() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::InternalError,
        BridgeErrorKind::Internal,
        false,
        "bridge operation failed internally",
    )
}

#[track_caller]
pub(crate) fn disposed_error() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::ClientDisposed,
        BridgeErrorKind::Internal,
        false,
        "bridge client is disposed",
    )
}

pub(crate) fn map_login_outcome(outcome: LoginOutcome) -> BridgeLoginOutcome {
    BridgeLoginOutcome {
        readiness: outcome.readiness,
        routes: outcome.routes.into_iter().map(map_route_login).collect(),
        profile: outcome.profile,
    }
}

fn map_route_login(result: RouteLoginResult) -> BridgeRouteLoginResult {
    BridgeRouteLoginResult {
        route: result.route,
        state: result.state,
        error: result.error.map(map_safe_error),
    }
}

pub(crate) fn map_safe_error(error: SafeError) -> BridgeSafeError {
    BridgeSafeError {
        diagnostic_json: error
            .context
            .as_ref()
            .and_then(ubaa_core::facade::ErrorDiagnostic::to_json),
        auth_stage: error.diagnostic.map(|value| value.stage.wire_name().into()),
        auth_reason: error
            .diagnostic
            .and_then(|value| value.reason)
            .map(|value| value.wire_name().into()),
        code: error.code.into(),
        kind: error.kind.into(),
        retryable: error.retryable,
        message: error.message,
    }
}

pub(crate) fn map_bootstrap_snapshot(snapshot: BootstrapSnapshot) -> BridgeBootstrapSnapshot {
    let masked_profile = snapshot.masked_profile.as_ref().map(masked_profile);
    let display_profile = snapshot
        .display_profile
        .map(ubaa_core::facade::CachedDisplayProfile::into_profile);
    BridgeBootstrapSnapshot {
        today_schedule: snapshot
            .today_schedule
            .map(|today| super::BridgeBootstrapTodaySchedule {
                classes: today.classes,
                date: today.date,
                fetched_at: today.fetched_at,
                complete: today.complete,
            }),
        week_schedule: snapshot
            .week_schedule
            .map(|week| super::BridgeBootstrapWeekSchedule {
                schedule: week.schedule,
                fetched_at: week.fetched_at,
                complete: week.complete,
            }),
        current_week: snapshot.current_week,
        home_todos: snapshot.projected_at.map_or_else(Vec::new, |now| {
            snapshot
                .home_todos
                .into_iter()
                .map(|entry| super::super::agenda::projection::entry(entry, now))
                .collect()
        }),
        home_sources: snapshot.home_sources.into_iter().map(Into::into).collect(),
        overlay_failure: snapshot
            .overlay_failure
            .map(|e| super::super::agenda::convert::error(e).failure),
        projected_at: snapshot.projected_at.map(Into::into),
        masked_profile,
        display_profile,
        campus_profile: snapshot.campus_profile,
        mutation_seq: i64::try_from(snapshot.mutation_seq).unwrap_or(i64::MAX),
        account_epoch: i64::try_from(snapshot.account_epoch).unwrap_or(i64::MAX),
    }
}

pub(crate) fn map_route(resolution: RouteResolution) -> BridgeRouteDecision {
    BridgeRouteDecision {
        resolved_route: resolution.mode,
        network: resolution.diagnostic.network,
        initial_route: resolution.diagnostic.initial_route,
        used_fallback: resolution.diagnostic.used_fallback,
    }
}
pub(crate) fn masked_profile(value: &ubaa_core::facade::CachedMaskedProfile) -> UserProfile {
    UserProfile {
        username: value.masked_username().map(str::to_owned),
        name: value.masked_name().map(str::to_owned),
        school_id: value.masked_school_id().map(str::to_owned),
        ..Default::default()
    }
}
