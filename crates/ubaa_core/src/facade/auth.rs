//! 聚合门面的全部 `&self` 认证、会话恢复与安全登出入口。

use std::sync::{Arc, atomic::Ordering};

use crate::domain::{
    AuthStatus, ConnectionMode, DualLoginInput, DualLoginPreparation, InteractiveLoginHandle,
    LoginInput, LoginOutcome, LoginReadiness, RequiredRecoveryControl, RouteLoginResult,
    RouteLoginState, SafeError, UserProfile,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::events::CoreEvent;

use super::client::UbaaClient;
use super::types::{CallerPinned, Operation, RoutedError, RoutedResult};

#[derive(Clone, Copy)]
pub(super) enum RequiredLoginKind<'a> {
    Explicit(Option<&'a InteractiveLoginHandle>),
    BoundRecovery,
}

impl UbaaClient {
    /// 校验当前任务所需路线。会话失效时自动使用 L0a iBUAA / L0b 单向凭据通道或 L1 单飞重认证。
    ///
    /// # Errors
    /// 当路线无法满足或重认证失败时返回安全路由错误。
    pub async fn recover_required_session(
        &self,
        feature: crate::domain::ReadonlyFeature,
    ) -> RoutedResult<AuthStatus> {
        let resolved = self
            .resolve_recovery_operation(Operation::Feature(feature))
            .await;
        self.recover_session_for_resolution(resolved).await
    }

    pub(super) async fn recover_session_for_resolution(
        &self,
        resolved: std::result::Result<super::RouteResolution, RoutedError>,
    ) -> RoutedResult<AuthStatus> {
        self.recover_session_for_resolution_with_control(resolved, None)
            .await
    }

    pub(super) async fn recover_session_for_resolution_with_control(
        &self,
        resolved: std::result::Result<super::RouteResolution, RoutedError>,
        control: Option<&RequiredRecoveryControl>,
    ) -> RoutedResult<AuthStatus> {
        match resolved {
            Ok(resolution) => {
                self.recover_resolved_session_with_control(resolution, control)
                    .await
            }
            Err(RoutedError {
                error,
                resolution: Some(resolution),
            }) if error.code == ErrorCode::AuthenticationRequired => self.finish_session_recovery(
                resolution,
                Err(error),
                self.read_recovery_batch.active_epoch(),
            ),
            Err(error) => Err(error),
        }
    }

    pub(super) async fn recover_resolved_session(
        &self,
        resolution: super::RouteResolution,
    ) -> RoutedResult<AuthStatus> {
        self.recover_resolved_session_with_control(resolution, None)
            .await
    }

    async fn recover_resolved_session_with_control(
        &self,
        resolution: super::RouteResolution,
        control: Option<&RequiredRecoveryControl>,
    ) -> RoutedResult<AuthStatus> {
        let epoch = self.read_recovery_batch.active_epoch();
        if crate::facade::operation_control::current().is_some() {
            return self
                .recover_resolved_session_inner(resolution, epoch, control)
                .await;
        }
        let fast_connect = resolution.policy == super::RoutePolicy::Auto
            && resolution.mode == ConnectionMode::Direct
            && resolution.diagnostic.network != crate::connection::NetworkState::Campus;
        let network = self.network_control();
        match network
            .run_read(
                resolution.mode,
                fast_connect,
                Box::pin(async {
                    Ok(self
                        .recover_resolved_session_inner(resolution, epoch, control)
                        .await)
                }),
            )
            .await
        {
            Ok(inner) => inner,
            Err(error) => Err(RoutedError {
                error,
                resolution: Some(resolution),
            }),
        }
    }

    async fn recover_resolved_session_inner(
        &self,
        resolution: super::RouteResolution,
        epoch: Option<u64>,
        control: Option<&RequiredRecoveryControl>,
    ) -> RoutedResult<AuthStatus> {
        if let Some(status) = self.cached_recovery_status(resolution.mode) {
            return self.finish_routed(resolution, Ok(status));
        }
        let lock = self.read_recovery_batch.route_probe_lock(resolution.mode);
        let _probe_guard = match &lock {
            Some(lock) => Some(lock.lock().await),
            None => None,
        };
        if let Some(status) = self.cached_recovery_status(resolution.mode) {
            return self.finish_routed(resolution, Ok(status));
        }
        let fast_connect = resolution.policy == super::RoutePolicy::Auto
            && resolution.mode == ConnectionMode::Direct
            && resolution.diagnostic.network != crate::connection::NetworkState::Campus;
        let mut rt = self.open_call(resolution.mode, fast_connect);
        rt.set_required_recovery_scope(control.cloned());
        let observed_gen = self.auth_tree.l1_gate(resolution.mode).current_gen();
        let status_res = crate::facade::operation_control::with_fast_connect(fast_connect, async {
            let mut clear = || ();
            crate::features::user::auth_status_for(
                &mut rt,
                &mut clear,
                self.expected_route_owner().as_deref(),
            )
            .await
        })
        .await;
        let result = match status_res {
            Ok(status) => Ok(status),
            Err(err) if err.permits_primary_reauth() => {
                if self.is_readonly_fork
                    || self.forked_direct_auth_gen.is_some()
                    || self.guard_latest_session_ownership().is_err()
                {
                    Err(err)
                } else if let Err(reauth_err) =
                    self.auth_tree.ensure_l1_reauth(&mut rt, observed_gen).await
                {
                    Err(reauth_err)
                } else {
                    crate::facade::operation_control::with_fast_connect(fast_connect, async {
                        let mut workflow = self
                            .auth_tree
                            .l1_gate(resolution.mode)
                            .workflow
                            .lock()
                            .await;
                        let mut clear = || workflow.clear();
                        crate::features::user::auth_status_for(
                            &mut rt,
                            &mut clear,
                            self.expected_route_owner().as_deref(),
                        )
                        .await
                    })
                    .await
                }
            }
            Err(err) => Err(err),
        };
        self.finish_session_recovery(resolution, result, epoch)
    }

    fn finish_session_recovery(
        &self,
        resolution: super::RouteResolution,
        result: Result<AuthStatus>,
        epoch: Option<u64>,
    ) -> RoutedResult<AuthStatus> {
        let result = result.and_then(|status| {
            if self
                .expected_route_owner()
                .is_some_and(|name| !status.user.matches_account(&name))
            {
                return Err(
                    UbaaError::authentication_required("恢复路线的账号与当前账号不一致")
                        .with_main_session_invalidated()
                        .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
                );
            }
            Ok(status)
        });
        let mut result = self.finish_routed(resolution, result);
        if let Ok(routed) = &result
            && let Some(epoch) = epoch
        {
            self.remember_recovery_status(routed.resolution.mode, epoch, &routed.data);
        }
        if let Err(err) = &mut result
            && err.error.code == ErrorCode::AuthenticationRequired
            && err.resolution.is_none()
        {
            err.resolution = Some(resolution);
        }
        result
    }

    /// 只登录明确指定的路线。
    ///
    /// # Errors
    /// 当认证失败、账号冲突或网络不可达时返回错误。
    pub async fn login_required_route(
        &self,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<CallerPinned<UserProfile>> {
        self.login_required_route_with_kind(route, input, RequiredLoginKind::Explicit(None))
            .await
    }

    /// 在交互登录意图下只登录明确指定的路线。
    ///
    /// # Errors
    /// 当交互句柄失效、认证失败或网络不可达时返回错误。
    pub async fn login_required_route_for(
        &self,
        login: &InteractiveLoginHandle,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<CallerPinned<UserProfile>> {
        self.login_required_route_with_kind(route, input, RequiredLoginKind::Explicit(Some(login)))
            .await
    }

    pub(super) async fn login_required_route_with_kind(
        &self,
        route: ConnectionMode,
        input: LoginInput,
        kind: RequiredLoginKind<'_>,
    ) -> Result<CallerPinned<UserProfile>> {
        self.login_required_route_with_kind_and_control(route, input, kind, None)
            .await
    }

    pub(super) async fn login_required_route_with_kind_and_control(
        &self,
        route: ConnectionMode,
        input: LoginInput,
        kind: RequiredLoginKind<'_>,
        control: Option<&RequiredRecoveryControl>,
    ) -> Result<CallerPinned<UserProfile>> {
        if let RequiredLoginKind::Explicit(Some(login)) = kind {
            login.ensure_owner(&self.interactive.cancellation)?;
            login.ensure_active()?;
        }
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        if self.login_changes_account(&input.username) {
            return Err(
                UbaaError::authentication_required("指定路线登录与当前账号不一致")
                    .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
            );
        }
        let mut rt = self.open_call(route, false);
        rt.set_required_recovery_scope(control.cloned());
        if let RequiredLoginKind::Explicit(Some(login)) = kind {
            rt.set_interactive_login_scope(Some(login.clone()));
        }
        let attempt = rt.begin_diagnostic_verification(self.raw_diagnostics.generation());
        let mut workflow = self.auth_tree.l1_gate(route).workflow.lock().await;
        let automatic = workflow.has_captcha_recognizer();
        let ibuaa = Arc::clone(&self.auth_tree.ibuaa);
        let outcome = attempt
            .scope(ibuaa.login(&mut rt, &mut workflow, input.clone(), automatic, None))
            .await;
        drop(workflow);
        match outcome {
            Ok(Ok(profile)) => {
                if self
                    .validate_login_profile(route, &profile, &input.username)
                    .is_none()
                {
                    let mut workflow = self.auth_tree.l1_gate(route).workflow.lock().await;
                    rt.clear_with(|| workflow.clear())?;
                    return Err(
                        UbaaError::authentication_required("SSO 身份与当前账号不一致")
                            .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
                    );
                }
                rt.confirm_diagnostic_identity(attempt, &profile, || {
                    let explicit_ok = match kind {
                        RequiredLoginKind::Explicit(Some(login)) => login.is_active(),
                        RequiredLoginKind::Explicit(None) | RequiredLoginKind::BoundRecovery => {
                            true
                        }
                    };
                    explicit_ok && control.is_none_or(|c| c.check().is_ok())
                });
                if let Some(school_id) = profile.school_id.as_deref() {
                    self.repository.identify_bound_sqlite(school_id);
                }
                self.auth_tree.l1_gate(route).bump_gen();
                self.auth_tree.clear_l0_cooldown();
                self.auth_tree.remember_username(
                    profile.school_id.as_deref().or(profile.username.as_deref()),
                );
                self.events.emit(CoreEvent::SessionChanged {
                    route: Some(route),
                    authenticated: true,
                });
                self.finish_caller_pinned(route, Ok(profile))
            }
            Ok(Err(error)) => self.finish_caller_pinned(route, Err(error)),
            Err(error) => Err(error.for_facade()),
        }
    }

    /// 预取两条路线的 SSO 登录页，清除先前未完成的待提交状态。
    pub async fn prepare_login(&self) -> DualLoginPreparation {
        if self.is_readonly_fork || self.forked_direct_auth_gen.is_some() {
            return failed_preparation(&UbaaError::invalid_input("只读实例不能执行登录"));
        }
        if let Err(error) = self
            .guard_latest_session_ownership()
            .and_then(|()| self.check_school_requests())
        {
            return failed_preparation(&error);
        }
        self.clear_interactive_context().await;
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
    /// 宿主权限受限、操作已停止、会话冲突或全部路线均无法完成且参数非法时返回错误。
    pub async fn login(&self, input: DualLoginInput) -> Result<LoginOutcome> {
        self.login_explicit(input, None).await
    }

    /// 使用宿主在排队前登记的登录意图执行双路线登录。
    ///
    /// # Errors
    /// 交互句柄失效、会话冲突或登录失败时返回错误。
    pub async fn login_for(
        &self,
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
        &self,
        input: DualLoginInput,
        login: Option<&InteractiveLoginHandle>,
    ) -> Result<LoginOutcome> {
        if self.is_readonly_fork || self.forked_direct_auth_gen.is_some() {
            return Err(UbaaError::invalid_input("只读实例不能执行登录"));
        }
        let generation = self.begin_explicit_login_diagnostics(login)?;
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        self.invalidate_read_recovery_batch();
        self.reset_campus_preference_for_login(&input.username);
        if login.is_some() {
            self.clear_interactive_state().await;
        } else {
            self.clear_interactive_context().await;
        }
        if self.login_changes_account(&input.username) {
            self.clear_account_for_login().await?;
        }
        let mut routes = Vec::with_capacity(2);
        let mut profile = None;
        let mut verified_identity: Option<String> = None;

        let shared_attempt = crate::auth::ibuaa::SharedAttempt::default();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let single = LoginInput {
                username: input.username.trim().to_owned(),
                password: input.password.clone(),
            };
            match self
                .login_route_with_attempt(route, single, generation, login, &shared_attempt)
                .await
            {
                Ok(user) => {
                    let candidate = self.validate_login_profile(route, &user, &input.username);
                    let Some(identity) = candidate else {
                        let error = self.reject_route_identity(route).await?;
                        routes.push(RouteLoginResult {
                            route,
                            state: RouteLoginState::Failed,
                            error: Some(safe_error(&error)),
                        });
                        continue;
                    };
                    verified_identity = Some(identity);
                    if profile.is_none() {
                        profile = Some(user);
                    }
                    routes.push(RouteLoginResult {
                        route,
                        state: RouteLoginState::Ready,
                        error: None,
                    });
                }
                Err(error) => {
                    if error.is_client_closed()
                        || crate::facade::operation_control::check().is_err()
                    {
                        return Err(error.for_facade());
                    }
                    routes.push(RouteLoginResult {
                        route,
                        state: RouteLoginState::Failed,
                        error: Some(safe_error(&error)),
                    });
                }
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
        let readiness = match ready {
            2 => LoginReadiness::AllReady,
            1 => LoginReadiness::Partial,
            _ => LoginReadiness::NoneReady,
        };
        if ready > 0 {
            self.record_explicit_login_success(&input.username, verified_identity);
        }
        Ok(LoginOutcome {
            readiness,
            routes: fixed_route_results(routes),
            profile,
        })
    }

    pub(super) fn login_changes_account(&self, username: &str) -> bool {
        self.expected_route_owner()
            .is_some_and(|expected| !expected.eq_ignore_ascii_case(username.trim()))
            && ![&self.direct_state, &self.webvpn_state]
                .into_iter()
                .any(|state| state.verified_owner_matches(username.trim()) == Some(true))
    }

    pub(super) async fn clear_account_for_login(&self) -> Result<()> {
        let _direct = self.auth_tree.l1_gate(ConnectionMode::Direct).lock().await;
        let _webvpn = self.auth_tree.l1_gate(ConnectionMode::WebVpn).lock().await;
        let _l0 = self.auth_tree.lock_l0().await;
        self.deactivate_bound_repository()?;
        self.auth_tree.ibuaa.clear_now()?;
        self.clear_login_routes()?;
        self.repository.unbind_sqlite();
        self.route_generation.fetch_add(1, Ordering::AcqRel);
        self.invalidate_read_recovery_batch();
        self.reset_campus_preference();
        self.bhpan_token.clear();
        Ok(())
    }

    fn deactivate_bound_repository(&self) -> Result<()> {
        self.repository.deactivate_sqlite().map_err(|error| {
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                error.to_string(),
            )
        })
    }

    pub(super) fn validate_login_profile(
        &self,
        route: ConnectionMode,
        profile: &UserProfile,
        requested: &str,
    ) -> Option<String> {
        let other = match route {
            ConnectionMode::Direct => ConnectionMode::WebVpn,
            ConnectionMode::WebVpn => ConnectionMode::Direct,
        };
        let established = self.state_for(other).account_name();
        super::verified_identity::compatible_login_identity(
            profile,
            requested,
            established.as_deref(),
        )
    }

    pub(super) fn clear_login_routes(&self) -> Result<()> {
        let revisions = self.sessions.clear_both()?;
        self.direct_state.clear_memory();
        self.webvpn_state.clear_memory();
        self.auth_tree.clear_all();
        self.business_sessions.discard_seeds();
        self.direct_state.set_session_revision(revisions.direct);
        self.webvpn_state.set_session_revision(revisions.webvpn);
        Ok(())
    }

    async fn reject_route_identity(&self, route: ConnectionMode) -> Result<UbaaError> {
        let mut workflow = self.auth_tree.l1_gate(route).workflow.lock().await;
        self.runtime_for(route).clear_with(|| workflow.clear())?;
        Ok(
            UbaaError::authentication_required("SSO 身份与所请求账号不一致")
                .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
        )
    }

    fn record_explicit_login_success(&self, username: &str, verified_identity: Option<String>) {
        self.auth_tree.clear_l0_cooldown();
        self.auth_tree.remember_username(Some(username));
        if let Some(identity) = verified_identity {
            self.repository.identify_bound_sqlite(&identity);
            *self
                .verified_login_generations
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) =
                Some(self.login_generations());
            *self
                .verified_login
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = Some((
                identity,
                uuid::Uuid::new_v4(),
                false,
                std::time::Instant::now(),
            ));
        }
        self.events.emit(CoreEvent::SessionChanged {
            route: None,
            authenticated: true,
        });
    }

    /// 清理两条路线流程及两个持久化槽位。
    ///
    /// # Errors
    /// 只读衍生实例拒绝注销，或清除凭据票据存储失败时返回错误。
    pub async fn logout(&self) -> Result<()> {
        if self.is_readonly_fork || self.forked_direct_auth_gen.is_some() {
            return Err(UbaaError::invalid_input("只读实例不能执行注销"));
        }
        self.raw_diagnostics.end_local_session();
        self.guard_latest_session_ownership()?;
        self.invalidate_read_recovery_batch();
        let cache_result = self.deactivate_bound_repository();
        let shared = self.shared_account_guard();
        let ticket_result = {
            let _permit = shared
                .as_ref()
                .map(super::SharedAccountGuard::acquire)
                .transpose()?;
            if let Err(error) = self.sessions.revoke_business_for_logout(
                crate::session::business_cache::Invalidation::RevokeAll,
            )? {
                tracing::warn!(code = ?error.code, "注销轮换业务会话缓存撤销令牌失败");
            }
            if let Some(dir) = &self.config_dir
                && let Ok(store) = crate::session::FileSessionStore::new(dir)
            {
                let _ = crate::session::business_cache::revoke_disk(
                    &store,
                    crate::session::business_cache::Invalidation::RevokeAll,
                );
            } else {
                self.business_sessions.discard_seeds();
            }
            self.auth_tree.ibuaa.clear_now()
        };
        self.clear_interactive_context().await;
        // 持 L1/L0 认证锁并推进代次，阻断登出瞬间在途 401 重建会话；并清除云打印隔离会话。
        let _direct_l1_guard = self.auth_tree.l1_gate(ConnectionMode::Direct).lock().await;
        let _webvpn_l1_guard = self.auth_tree.l1_gate(ConnectionMode::WebVpn).lock().await;
        let _l0_guard = self.auth_tree.lock_l0().await;
        self.auth_tree.l1_gate(ConnectionMode::Direct).bump_gen();
        self.auth_tree.l1_gate(ConnectionMode::WebVpn).bump_gen();
        *self
            .cloud_print
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let mut rt = self.open_call(route, false);
            let mut wf = self.auth_tree.l1_gate(route).workflow.lock().await;
            let () = wf.remote_logout(&mut rt).await;
            rt.clear_memory();
            wf.clear();
        }
        let revisions = self.sessions.clear_both()?;
        self.direct_state.set_session_revision(revisions.direct);
        self.webvpn_state.set_session_revision(revisions.webvpn);
        self.reset_campus_preference();
        self.auth_tree.clear_all();
        self.repository.unbind_sqlite();
        self.events.emit(CoreEvent::SessionChanged {
            route: None,
            authenticated: false,
        });
        cache_result?;
        ticket_result
    }

    /// 检验两条路线的现有持久化会话并聚合状态。
    ///
    /// # Errors
    /// 操作被停止门控阻断、会话所有权冲突或检查状态失败时返回错误。
    pub async fn auth_status(&self) -> Result<LoginOutcome> {
        self.clear_on_session_conflict()?;
        self.check_school_requests()?;
        if self.interactive.inner.lock().await.current_login.is_some() {
            self.guard_latest_session_ownership()?;
        }
        self.clear_interactive_context().await;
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
                Err(error) => {
                    if error.is_client_closed()
                        || crate::facade::operation_control::check().is_err()
                    {
                        return Err(error.for_facade());
                    }
                    routes.push(RouteLoginResult {
                        route,
                        state: RouteLoginState::Failed,
                        error: Some(safe_error(&error)),
                    });
                }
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

    async fn prepare_route(&self, route: ConnectionMode) -> Result<()> {
        let mut rt = self.open_call(route, false);
        let mut wf = self.auth_tree.l1_gate(route).workflow.lock().await;
        wf.prepare_login(&mut rt).await
    }

    async fn login_route_with_attempt(
        &self,
        route: ConnectionMode,
        input: LoginInput,
        generation: u64,
        login: Option<&InteractiveLoginHandle>,
        shared: &crate::auth::ibuaa::SharedAttempt,
    ) -> Result<UserProfile> {
        let mut rt = self.open_call(route, false);
        rt.set_interactive_login_scope(login.cloned());
        let attempt = rt.begin_diagnostic_verification(generation);
        let gate = self.auth_tree.l1_gate(route);
        let mut wf = gate.workflow.lock().await;
        let ibuaa = Arc::clone(&self.auth_tree.ibuaa);
        let outcome = attempt
            .scope(ibuaa.login(&mut rt, &mut wf, input, false, Some(shared)))
            .await;
        drop(wf);
        let user = outcome??;
        gate.bump_gen();
        rt.confirm_diagnostic_identity(attempt, &user, || {
            login.is_none_or(InteractiveLoginHandle::is_active)
        });
        Ok(user)
    }

    pub(super) async fn auth_status_route(&self, route: ConnectionMode) -> Result<AuthStatus> {
        let mut rt = self.open_call(route, false);
        let mut wf = self.auth_tree.l1_gate(route).workflow.lock().await;
        let mut clear = || wf.clear();
        crate::features::user::auth_status_for(
            &mut rt,
            &mut clear,
            self.expected_route_owner().as_deref(),
        )
        .await
    }

    pub(super) fn clear_on_session_conflict(&self) -> Result<()> {
        if self.sessions.is_conflicted() {
            if !self.session_conflict_seen.swap(true, Ordering::AcqRel) {
                self.clear_all_memory();
            }
            return Err(crate::session::DualSessionCoordinator::conflict_error());
        }
        Ok(())
    }
}

fn failed_preparation(error: &UbaaError) -> DualLoginPreparation {
    DualLoginPreparation {
        routes: [
            failed_route(ConnectionMode::Direct, error),
            failed_route(ConnectionMode::WebVpn, error),
        ],
    }
}

fn fixed_route_results(routes: Vec<RouteLoginResult>) -> [RouteLoginResult; 2] {
    let mut iter = routes.into_iter();
    [
        iter.next().unwrap_or_else(|| {
            failed_route(ConnectionMode::Direct, &UbaaError::session_conflict())
        }),
        iter.next().unwrap_or_else(|| {
            failed_route(ConnectionMode::WebVpn, &UbaaError::session_conflict())
        }),
    ]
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
