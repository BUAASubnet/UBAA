//! 聚合认证、状态与注销流程。

use crate::domain::{
    AuthStatus, ConnectionMode, DualLoginInput, DualLoginPreparation, InteractiveLoginHandle,
    LoginInput, LoginOutcome, LoginReadiness, RouteLoginResult, RouteLoginState, SafeError,
    UserProfile,
};
use crate::error::{AuthReason, ErrorCode, Result, UbaaError};
use crate::features::user;
use crate::session::DualSessionCoordinator;

use super::client::UbaaClient;
use super::routing::routed_error;
use super::types::{Operation, RoutedError, RoutedResult};

pub(super) enum RequiredLoginKind<'a> {
    Explicit(Option<&'a InteractiveLoginHandle>),
    BoundRecovery,
}

impl UbaaClient {
    /// 校验当前任务所需路线。会话失效时可使用宿主已绑定且允许恢复的原生票据。
    ///
    /// # Errors
    ///
    /// 路线无本地会话、校验失败或会话所有权冲突时返回带实际路线的错误。
    pub async fn recover_required_session(
        &mut self,
        feature: crate::domain::ReadonlyFeature,
    ) -> RoutedResult<AuthStatus> {
        let resolved = self
            .resolve_recovery_operation(Operation::Feature(feature))
            .await;
        self.recover_session_for_resolution(resolved).await
    }

    pub(super) async fn recover_session_for_resolution(
        &mut self,
        resolved: std::result::Result<super::RouteResolution, RoutedError>,
    ) -> RoutedResult<AuthStatus> {
        match resolved {
            Ok(resolution) => self.recover_resolved_session(resolution).await,
            Err(RoutedError {
                error,
                resolution: Some(resolution),
            }) if error.code == ErrorCode::AuthenticationRequired => {
                self.finish_session_recovery(
                    resolution,
                    Err(error),
                    self.read_recovery_batch.active_epoch(),
                )
                .await
            }
            Err(error) => Err(error),
        }
    }

    pub(super) async fn recover_resolved_session(
        &mut self,
        resolution: super::RouteResolution,
    ) -> RoutedResult<AuthStatus> {
        let route = resolution.mode;
        if let Some(status) = self.cached_recovery_status(route) {
            return self.finish_routed(resolution, Ok(status));
        }
        if crate::facade::operation_control::current().is_some() {
            return Box::pin(self.recover_resolved_session_inner(resolution)).await;
        }
        let fast_connect = resolution.policy == crate::domain::RoutePolicy::Auto
            && route == ConnectionMode::Direct
            && resolution.diagnostic.network == crate::connection::NetworkState::OffCampus;
        let network = self.network_control();
        Box::pin(network.run_read(route, fast_connect, async {
            self.recover_resolved_session_inner(resolution)
                .await
                .map_err(|error| error.error)
        }))
        .await
        .map_err(|error| routed_error(error, resolution))
    }

    async fn recover_resolved_session_inner(
        &mut self,
        resolution: super::RouteResolution,
    ) -> RoutedResult<AuthStatus> {
        let route = resolution.mode;
        let route_probe = match self.read_recovery_batch.route_probe_lock(route) {
            Some(lock) => Some(lock.lock_owned().await),
            None => None,
        };
        let batch_epoch = if route_probe.is_some() {
            self.guard_latest_session_ownership()
                .map_err(|error| routed_error(error, resolution))?;
            if let Some(status) = self.cached_recovery_status(route) {
                return self.finish_routed(resolution, Ok(status));
            }
            self.read_recovery_batch.active_epoch()
        } else {
            None
        };
        let result = self.auth_status_route(route).await;
        self.finish_session_recovery(resolution, result, batch_epoch)
            .await
    }

    async fn finish_session_recovery(
        &mut self,
        resolution: super::RouteResolution,
        result: Result<AuthStatus>,
        batch_epoch: Option<u64>,
    ) -> RoutedResult<AuthStatus> {
        let result = match result {
            Err(error)
                if error.code == ErrorCode::AuthenticationRequired
                    && !error.auth_diagnostic().is_some_and(|diagnostic| {
                        diagnostic.reason == Some(AuthReason::IdentityMismatch)
                    }) =>
            {
                let ibuaa = self.ibuaa.clone();
                let (runtime, auth) = self.route_parts_for(resolution.mode);
                match Box::pin(ibuaa.recover_bound_ticket(runtime, auth)).await {
                    Ok(Some(recovered)) => Ok(recovered),
                    Ok(None) => Err(error),
                    Err(stopped) => Err(stopped),
                }
            }
            result => result,
        };
        let recovered = self.finish_routed(resolution, result)?;
        if let Some(epoch) = batch_epoch {
            self.guard_latest_session_ownership()
                .map_err(|error| routed_error(error, resolution))?;
            self.remember_recovery_status(resolution.mode, epoch, &recovered.data);
        }
        Ok(recovered)
    }

    /// 登录校验结果指定的所需路线，不附带另一条路线的认证。
    ///
    /// # Errors
    /// 双槽所有权冲突或所选路线的原认证流程失败时返回稳定错误。
    pub async fn login_required_route(
        &mut self,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<super::types::CallerPinned<UserProfile>> {
        self.login_required_route_with_kind(route, input, RequiredLoginKind::Explicit(None))
            .await
    }

    /// 使用宿主在排队前登记的登录意图认证固定路线。
    ///
    /// # Errors
    /// 排队期间被撤销或认证失败时返回稳定错误。
    pub async fn login_required_route_for(
        &mut self,
        login: &InteractiveLoginHandle,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<super::types::CallerPinned<UserProfile>> {
        self.login_required_route_with_kind(route, input, RequiredLoginKind::Explicit(Some(login)))
            .await
    }

    pub(super) async fn login_required_route_with_kind(
        &mut self,
        route: ConnectionMode,
        input: LoginInput,
        kind: RequiredLoginKind<'_>,
    ) -> Result<super::types::CallerPinned<UserProfile>> {
        let scope = match &kind {
            RequiredLoginKind::Explicit(login) => *login,
            RequiredLoginKind::BoundRecovery => None,
        };
        let generation = match kind {
            RequiredLoginKind::Explicit(login) => self.begin_explicit_login_diagnostics(login)?,
            RequiredLoginKind::BoundRecovery => self.raw_diagnostics.generation(),
        };
        self.verified_login = None;
        self.guard_latest_session_ownership()?;
        self.runtime_for(route).check_school_requests()?;
        self.invalidate_read_recovery_batch();
        let expected = input.username.trim().to_owned();
        if matches!(kind, RequiredLoginKind::Explicit(_)) {
            self.reset_campus_preference_for_login(&expected);
        }
        let ibuaa = self.ibuaa.clone();
        let (runtime, auth) = self.route_parts_for(route);
        let attempt = runtime.begin_diagnostic_verification(generation);
        let mut runtime = runtime.install_interactive_login_scope(scope.cloned());
        let result = attempt
            .scope(Box::pin(ibuaa.login(&mut runtime, auth, input, true, None)))
            .await
            .and_then(std::convert::identity);
        drop(runtime);
        self.clear_on_session_conflict()?;
        if let Ok(profile) = &result
            && login_profile_matches(profile, &expected, false)
        {
            self.runtime_for(route)
                .confirm_diagnostic_identity(attempt, profile, || true);
        }
        result
            .map(|data| super::types::CallerPinned {
                data,
                pinned_route: route,
            })
            .map_err(UbaaError::for_facade)
    }

    /// 按固定 Direct、`WebVPN` 顺序准备两条路线并返回安全路线状态。
    pub async fn prepare_login(&mut self) -> DualLoginPreparation {
        if let Err(error) = self
            .guard_latest_session_ownership()
            .and_then(|()| self.check_school_requests())
        {
            return failed_preparation(&error);
        }
        self.clear_interactive_context();
        let mut routes = Vec::with_capacity(2);
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let preparation = self.prepare_route(route).await;
            routes.push(match preparation {
                Ok(()) => ready_route(route),
                Err(error) => failed_route(route, &error),
            });
            if self.sessions.is_conflicted() {
                break;
            }
        }
        if let Err(error) = self.clear_on_session_conflict() {
            return failed_preparation(&error);
        }
        DualLoginPreparation {
            routes: fixed_route_results(routes),
        }
    }

    /// 分别向 Direct 和 `WebVPN` 提交凭据，并保留部分成功结果。
    ///
    /// # Errors
    ///
    /// 双路线会话所有权或协调状态发生冲突时返回错误；单路线认证失败保留在返回结果中。
    pub async fn login(&mut self, input: DualLoginInput) -> Result<LoginOutcome> {
        self.login_explicit(input, None).await
    }

    /// 使用宿主在排队前登记的登录意图执行双路线登录。
    ///
    /// # Errors
    /// 排队期间被撤销或认证流程失败时返回稳定错误。
    pub async fn login_for(
        &mut self,
        login: &InteractiveLoginHandle,
        input: DualLoginInput,
    ) -> Result<LoginOutcome> {
        self.login_explicit(input, Some(login)).await
    }

    fn begin_explicit_login_diagnostics(
        &self,
        login: Option<&InteractiveLoginHandle>,
    ) -> Result<u64> {
        if let Some(login) = login {
            login.ensure_owner(&self.interactive.cancellation)?;
        }
        let generation = self
            .raw_diagnostics
            .begin_explicit(self.raw_diagnostics.generation(), || {
                login.is_none_or(InteractiveLoginHandle::is_active)
            });
        if let Some(login) = login {
            login.ensure_active()?;
        }
        Ok(generation)
    }

    async fn login_explicit(
        &mut self,
        input: DualLoginInput,
        login: Option<&InteractiveLoginHandle>,
    ) -> Result<LoginOutcome> {
        let generation = self.begin_explicit_login_diagnostics(login)?;
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        self.invalidate_read_recovery_batch();
        self.reset_campus_preference_for_login(&input.username);
        if login.is_some() {
            self.clear_interactive_state();
        } else {
            self.clear_interactive_context();
        }
        let mut routes = Vec::with_capacity(2);
        let mut profile = None;
        let mut identities = Vec::new();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let login = self
                .login_route(
                    route,
                    generation,
                    login,
                    LoginInput {
                        username: input.username.clone(),
                        password: input.password.clone(),
                    },
                )
                .await;
            self.clear_on_session_conflict()?;
            let login = login.map_err(UbaaError::for_facade)?;
            if let Ok(ref current) = login {
                identities.push(super::verified_identity::login_identity(
                    current,
                    &input.username,
                ));
            }
            let (route_result, current) = Self::finish_route_login(route, login);
            if profile.is_none() {
                profile = current;
            }
            routes.push(route_result);
            if self.sessions.is_conflicted() {
                break;
            }
        }
        self.clear_on_session_conflict()?;
        let ready = routes
            .iter()
            .filter(|route| route.state == RouteLoginState::Ready)
            .count();
        let readiness = match ready {
            2 => LoginReadiness::AllReady,
            1 => LoginReadiness::Partial,
            _ => LoginReadiness::NoneReady,
        };
        if let Some(Some(identity)) = identities.first()
            && self.active_routes().len() == ready
            && identities
                .iter()
                .all(|value| value.as_ref() == Some(identity))
        {
            self.verified_login_generations = Some(self.login_generations());
            self.verified_login = Some((
                identity.clone(),
                uuid::Uuid::new_v4(),
                false,
                std::time::Instant::now(),
            ));
        }
        Ok(LoginOutcome {
            readiness,
            routes: fixed_route_results(routes),
            profile,
        })
    }

    /// 清理两条路线流程及两个持久化槽位。
    ///
    /// # Errors
    ///
    /// 会话所有权已失效或无法原子清理持久化槽位时返回错误。
    pub async fn logout(&mut self) -> Result<()> {
        self.direct_runtime.ensure_primary_client()?;
        self.raw_diagnostics.end_local_session();
        self.guard_latest_session_ownership()?;
        self.invalidate_read_recovery_batch();
        let ticket_result = {
            let _permit = self
                .shared_account_guard()
                .as_ref()
                .map(super::SharedAccountGuard::acquire)
                .transpose()?;
            if self
                .sessions
                .revoke_business_for_logout(
                    crate::session::business_cache::Invalidation::RevokeAll,
                )?
                .is_err()
            {
                tracing::warn!("注销前撤销业务会话缓存失败");
                if let Some(dir) = &self.config_dir
                    && let Err(error) = std::fs::remove_file(dir.join("business_session.json"))
                    && error.kind() != std::io::ErrorKind::NotFound
                {
                    tracing::warn!(error = %error, "注销兜底删除 business_session.json 失败");
                }
            }
            self.ibuaa.clear_now()
        };
        self.reset_campus_preference();
        self.cloud_print = None;
        self.clear_interactive_context();
        self.direct_auth
            .remote_logout(&mut self.direct_runtime)
            .await;
        self.webvpn_auth
            .remote_logout(&mut self.webvpn_runtime)
            .await;
        self.direct_runtime.clear_memory();
        self.webvpn_runtime.clear_memory();
        self.direct_auth.clear();
        self.webvpn_auth.clear();
        let _permit = self
            .direct_runtime
            .shared_account
            .as_ref()
            .map(super::SharedAccountGuard::acquire)
            .transpose()?;
        let revisions = self.sessions.clear_both()?;
        self.business_sessions.discard_seeds();
        self.direct_runtime.set_session_revision(revisions.direct);
        self.webvpn_runtime.set_session_revision(revisions.webvpn);
        ticket_result
    }

    /// 校验两条持久化路线会话，并保留部分成功结果。
    ///
    /// # Errors
    ///
    /// 双路线协调器已进入冲突终态时返回错误；单路线校验失败保留在返回结果中。
    pub async fn auth_status(&mut self) -> Result<LoginOutcome> {
        self.clear_on_session_conflict()?;
        self.check_school_requests()?;
        // 仅清交互准备状态前增加所有权预检，普通 status 保留既有首路线校验顺序。
        if self.interactive.current_login.is_some() {
            self.guard_latest_session_ownership()?;
        }
        self.clear_interactive_context();
        let mut routes = Vec::with_capacity(2);
        let mut profile = None;
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            match self.auth_status_route(route).await {
                Ok(status) => {
                    if profile.is_none() {
                        profile = Some(status.user);
                    }
                    routes.push(RouteLoginResult {
                        route,
                        state: RouteLoginState::Ready,
                        error: None,
                    });
                }
                Err(error) => routes.push(RouteLoginResult {
                    route,
                    state: RouteLoginState::Failed,
                    error: Some(safe_error(&error)),
                }),
            }
            if self.sessions.is_conflicted() {
                break;
            }
        }
        self.clear_on_session_conflict()?;
        let ready = routes
            .iter()
            .filter(|route| route.state == RouteLoginState::Ready)
            .count();
        Ok(LoginOutcome {
            readiness: match ready {
                2 => LoginReadiness::AllReady,
                1 => LoginReadiness::Partial,
                _ => LoginReadiness::NoneReady,
            },
            routes: fixed_route_results(routes),
            profile,
        })
    }

    async fn prepare_route(&mut self, route: ConnectionMode) -> Result<()> {
        let (runtime, auth) = self.route_parts_for(route);
        let attempt = runtime.begin_diagnostic_verification(runtime.diagnostics.generation());
        attempt
            .scope(auth.prepare_login(runtime))
            .await
            .map_err(|error| error.with_auth_stage(crate::error::AuthStage::LoginPage))
    }

    fn finish_route_login(
        route: ConnectionMode,
        login: Result<UserProfile>,
    ) -> (RouteLoginResult, Option<UserProfile>) {
        match login {
            Ok(profile) => (ready_route(route), Some(profile)),
            Err(error) => (
                RouteLoginResult {
                    route,
                    state: RouteLoginState::Failed,
                    error: Some(safe_error(
                        &error.with_auth_stage(crate::error::AuthStage::Submission),
                    )),
                },
                None,
            ),
        }
    }

    async fn login_route(
        &mut self,
        route: ConnectionMode,
        generation: u64,
        scope: Option<&InteractiveLoginHandle>,
        input: LoginInput,
    ) -> Result<Result<UserProfile>> {
        let expected = input.username.trim().to_owned();
        let ibuaa = self.ibuaa.clone();
        let (runtime, auth) = self.route_parts_for(route);
        let attempt = runtime.begin_diagnostic_verification(generation);
        let mut guarded = runtime.install_interactive_login_scope(scope.cloned());
        let result = attempt
            .scope(Box::pin(ibuaa.login(
                &mut guarded,
                auth,
                input,
                false,
                None,
            )))
            .await;
        drop(guarded);
        let result = result?;
        if let Ok(profile) = &result
            && login_profile_matches(profile, &expected, false)
        {
            runtime.confirm_diagnostic_identity(attempt, profile, || true);
        }
        Ok(result)
    }

    pub(super) async fn auth_status_route(&mut self, route: ConnectionMode) -> Result<AuthStatus> {
        let (runtime, auth) = self.route_parts_for(route);
        let generation = runtime.authentication_generation();
        let mut clear_workflow = || auth.clear();
        let result = user::auth_status(runtime, &mut clear_workflow).await;
        if runtime.authentication_generation() == generation {
            self.invalidate_recovery_on_error(&result);
        } else {
            self.invalidate_read_recovery_batch();
        }
        result
    }

    pub(super) fn clear_on_session_conflict(&mut self) -> Result<()> {
        if self.sessions.is_conflicted() {
            if !std::mem::replace(&mut self.session_conflict_seen, true) {
                self.clear_runtime_memory();
            }
            Err(DualSessionCoordinator::conflict_error())
        } else {
            Ok(())
        }
    }
}
pub(super) fn login_profile_matches(user: &UserProfile, expected: &str, ignore_case: bool) -> bool {
    [user.school_id.as_deref(), user.username.as_deref()]
        .into_iter()
        .flatten()
        .any(|name| name == expected || (ignore_case && name.eq_ignore_ascii_case(expected)))
}

fn failed_preparation(error: &UbaaError) -> DualLoginPreparation {
    let error = safe_error(error);
    DualLoginPreparation {
        routes: [ConnectionMode::Direct, ConnectionMode::WebVpn].map(|route| RouteLoginResult {
            route,
            state: RouteLoginState::Failed,
            error: Some(error.clone()),
        }),
    }
}

fn fixed_route_results(routes: Vec<RouteLoginResult>) -> [RouteLoginResult; 2] {
    routes
        .try_into()
        .expect("completed aggregate operations always produce Direct and WebVPN results")
}

fn ready_route(route: ConnectionMode) -> RouteLoginResult {
    RouteLoginResult {
        route,
        state: RouteLoginState::Ready,
        error: None,
    }
}

fn failed_route(route: ConnectionMode, error: &UbaaError) -> RouteLoginResult {
    RouteLoginResult {
        route,
        state: RouteLoginState::Failed,
        error: Some(safe_error(error)),
    }
}

pub(super) fn safe_error(error: &UbaaError) -> SafeError {
    let code = serde_json::to_string(&error.code)
        .unwrap_or_else(|_| "\"internal_error\"".into())
        .trim_matches('"')
        .to_owned();
    let kind = serde_json::to_string(&error.kind)
        .unwrap_or_else(|_| "\"internal\"".into())
        .trim_matches('"')
        .to_owned();
    SafeError {
        context: Some(error.diagnostic().clone()),
        diagnostic: error.auth_diagnostic(),
        code,
        kind,
        retryable: error.facade_retryable(),
        message: error.message.clone(),
    }
}
