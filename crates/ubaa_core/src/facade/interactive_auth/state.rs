//! 交互流程内部状态；不保留密码、答案或已返回的像素。

use std::sync::Arc;
use std::time::Instant;

use crate::domain::{
    CaptchaChallenge, CaptchaFrame, ConnectionMode, InteractiveLoginCancellation,
    InteractiveLoginHandle, InteractiveLoginOutcome, InteractiveRouteResult, InteractiveRouteState,
    LoginReadiness, SafeError, UserProfile,
};
use crate::error::UbaaError;
use crate::ports::diagnostics::{CaptureScope, DiagnosticAttempt};
use crate::upstream::interactive_auth::ImageCaptchaPage;

pub(crate) struct InteractiveAuthController {
    pub(crate) cancellation: InteractiveLoginCancellation,
    pub(crate) inner: std::sync::Mutex<InteractiveAuthState>,
    pub(crate) clock: std::sync::RwLock<Arc<dyn Fn() -> Instant + Send + Sync>>,
}

impl Default for InteractiveAuthController {
    fn default() -> Self {
        Self {
            cancellation: InteractiveLoginCancellation::default(),
            inner: std::sync::Mutex::new(InteractiveAuthState::default()),
            clock: std::sync::RwLock::new(Arc::new(Instant::now)),
        }
    }
}

impl InteractiveAuthController {
    pub(crate) fn lock_inner(&self) -> std::sync::MutexGuard<'_, InteractiveAuthState> {
        self.inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn now(&self) -> Instant {
        (self
            .clock
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner))()
    }
}

#[derive(Default)]
pub(crate) struct InteractiveAuthState {
    pub(crate) context: Option<InteractiveContext>,
    pub(crate) current_login: Option<InteractiveLoginHandle>,
    pub(crate) pending_diagnostics: Option<Box<PendingLoginDiagnostics>>,
    pub(crate) next_challenge: u64,
}

pub(crate) struct PendingLoginDiagnostics {
    pub(crate) generation: u64,
    pub(crate) routes: [Option<(UserProfile, Option<DiagnosticAttempt>)>; 2],
}

pub(crate) struct PendingCaptcha {
    pub(crate) handle: CaptchaChallenge,
    pub(crate) page: ImageCaptchaPage,
}

pub(crate) struct StoredRoute {
    pub(crate) state: InteractiveRouteState,
    pub(crate) pending: Option<PendingCaptcha>,
    pub(crate) error: Option<SafeError>,
    pub(crate) profile: Option<UserProfile>,
    pub(crate) automatic_attempted: bool,
    pub(crate) cookies: Option<crate::session::CookieJar>,
    pub(crate) diagnostics: Option<DiagnosticAttempt>,
}

impl Default for StoredRoute {
    fn default() -> Self {
        Self {
            state: InteractiveRouteState::Failed,
            pending: None,
            error: None,
            profile: None,
            automatic_attempted: false,
            cookies: None,
            diagnostics: None,
        }
    }
}

pub(crate) struct InteractiveContext {
    pub(crate) login: InteractiveLoginHandle,
    pub(crate) diagnostic_generation: u64,
    pub(crate) routes: [StoredRoute; 2],
    pub(crate) required_route: Option<ConnectionMode>,
    pub(crate) keep_route_policy: bool,
}

impl InteractiveContext {
    pub(super) fn route_diagnostics(
        &mut self,
        index: usize,
        runtime: &mut crate::runtime::ClientRuntime,
    ) -> CaptureScope {
        self.routes[index]
            .diagnostics
            .get_or_insert_with(|| {
                runtime.begin_diagnostic_verification(self.diagnostic_generation)
            })
            .capture_scope()
    }

    pub(super) fn fail_route_diagnostics(&mut self, index: usize, error: Option<&UbaaError>) {
        if let Some(attempt) = self.routes[index].diagnostics.take()
            && !error.is_some_and(UbaaError::is_identity_mismatch)
        {
            attempt.fail_login(self.login.username());
        }
    }

    pub(crate) fn outcome(
        &self,
        mut frames: [Option<CaptchaFrame>; 2],
        now: Instant,
    ) -> InteractiveLoginOutcome {
        let ready = self
            .routes
            .iter()
            .filter(|route| route.state == InteractiveRouteState::Ready)
            .count();
        InteractiveLoginOutcome {
            login: self.login.clone(),
            routes: std::array::from_fn(|index| InteractiveRouteResult {
                route: route_at(index),
                state: self.routes[index].state,
                challenge: self.routes[index]
                    .pending
                    .as_ref()
                    .map(|pending| pending.handle.clone()),
                valid_for_millis: self.routes[index]
                    .pending
                    .as_ref()
                    .map_or(0, |pending| pending.handle.remaining_millis(now)),
                frame: frames[index].take(),
                error: self.routes[index].error.clone(),
            }),
            readiness: match ready {
                2 => LoginReadiness::AllReady,
                1 => LoginReadiness::Partial,
                _ => LoginReadiness::NoneReady,
            },
            profile: self.routes.iter().find_map(|route| route.profile.clone()),
            required_route: self.required_route,
        }
    }
}

pub(super) const fn route_at(index: usize) -> ConnectionMode {
    if index == 0 {
        ConnectionMode::Direct
    } else {
        ConnectionMode::WebVpn
    }
}

pub(super) const fn route_index(route: ConnectionMode) -> usize {
    match route {
        ConnectionMode::Direct => 0,
        ConnectionMode::WebVpn => 1,
    }
}

pub(super) fn safe_interactive_error(error: &UbaaError) -> SafeError {
    let mut safe = super::super::auth::safe_error(error);
    if error.is_campus_network_required() {
        return safe;
    }
    // 不保留上游认证错误文本，防止其中回显答案、execution 或完整 HTML。
    safe.message = match safe.diagnostic.and_then(|value| value.reason) {
        Some(crate::error::AuthReason::IdentityMismatch) => "登录身份核对失败",
        Some(crate::error::AuthReason::CaptchaExpired) => "登录验证已失效，请重新验证",
        Some(crate::error::AuthReason::VerificationIncomplete) => "登录验证未通过，请重新验证",
        _ => "登录验证未完成，请重试。",
    }
    .into();
    safe
}
