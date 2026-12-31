//! 聚合门面的全部 `&self` 认证、会话恢复与安全登出入口。

use std::sync::{Arc, atomic::Ordering};

use crate::domain::{
    AuthStatus, ConnectionMode, DualLoginInput, InteractiveLoginHandle, LoginInput, LoginOutcome,
    LoginReadiness, RouteLoginResult, RouteLoginState, SafeError, UserProfile,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::events::CoreEvent;

use super::client::UbaaClient;
#[cfg(any(test, feature = "test-support"))]
use super::types::CallerPinned;
use super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// 重新检测当前网络并核验所需连接；Auto 校外准备 `WebVPN` 会话。
    /// # Errors
    /// 缺少会话、认证或所有权失败保留实际需要的路线。
    #[cfg(any(test, feature = "test-support"))]
    pub async fn recover_connection_session(&self) -> RoutedResult<AuthStatus> {
        self.check_school_requests()
            .map_err(|error| super::RoutedError {
                error: error.for_facade(),
                resolution: None,
            })?;
        self.routing.invalidate_probe();
        let resolved = self
            .resolve_operation(super::types::Operation::ConnectionRecovery)
            .await;
        self.recover_session_for_resolution(resolved.map(|selection| selection.resolution))
            .await
    }

    /// 在云盘专用路线能力通过后读取学校身份。
    /// # Errors
    /// 未支持路线或认证失败时保留原错误。
    pub async fn recover_bhpan_session(&self) -> RoutedResult<AuthStatus> {
        let resolved = self.resolve_operation(super::types::Operation::Bhpan).await;
        self.recover_session_for_resolution(resolved.map(|selection| selection.resolution))
            .await
    }

    /// 校验用户资料所需路线，不提交密码。
    /// # Errors
    /// 路线不可用或会话过期时保留原错误。
    pub async fn recover_user_session(&self) -> RoutedResult<AuthStatus> {
        let resolved = self
            .resolve_recovery_operation(super::types::Operation::User)
            .await;
        self.recover_session_for_resolution(resolved).await
    }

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
        match resolved {
            Ok(resolution) => self.recover_resolved_session(resolution).await,
            Err(RoutedError {
                error,
                resolution: Some(resolution),
            }) if error.code == ErrorCode::AuthenticationRequired => {
                self.finish_session_recovery(resolution, Err(error))
            }
            Err(error) => Err(error),
        }
    }

    pub(super) async fn recover_resolved_session(
        &self,
        mut resolution: super::RouteResolution,
    ) -> RoutedResult<AuthStatus> {
        let fast_connect = resolution.policy == super::RoutePolicy::Auto
            && resolution.mode == ConnectionMode::Direct
            && resolution.diagnostic.network != crate::connection::NetworkState::Campus;
        let mut rt = self.open_call(resolution.mode, fast_connect);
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
                if self.guard_latest_session_ownership().is_err() {
                    Err(err)
                } else {
                    let outcome = self.auth_tree.ensure_l1_reauth(&mut rt, observed_gen).await;
                    match outcome {
                        Err(error) => return self.finish_session_recovery(resolution, Err(error)),
                        Ok(crate::auth::tree::ReauthOutcome::Refreshed { .. }) => {
                            resolution.auth_recovered = true;
                        }
                        Ok(crate::auth::tree::ReauthOutcome::Coalesced { .. }) => {}
                    }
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
        self.finish_session_recovery(resolution, result)
    }

    fn finish_session_recovery(
        &self,
        resolution: super::RouteResolution,
        result: Result<AuthStatus>,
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
        if let Err(err) = &mut result
            && err.error.code == ErrorCode::AuthenticationRequired
            && err.resolution.is_none()
        {
            err.resolution = Some(resolution);
        }
        result
    }

    #[cfg(any(test, feature = "test-support"))]
    /// 只登录明确指定的路线。
    ///
    /// # Errors
    /// 当认证失败、账号冲突或网络不可达时返回错误。
    pub async fn login_required_route(
        &self,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<CallerPinned<UserProfile>> {
        self.login_required_route_inner(route, input, None).await
    }

    /// 在交互登录意图下只登录明确指定的路线。
    ///
    /// # Errors
    /// 当交互句柄失效、认证失败或网络不可达时返回错误。
    #[cfg(any(test, feature = "test-support"))]
    pub async fn login_required_route_for(
        &self,
        login: &InteractiveLoginHandle,
        route: ConnectionMode,
        input: LoginInput,
    ) -> Result<CallerPinned<UserProfile>> {
        self.login_required_route_inner(route, input, Some(login))
            .await
    }

    #[cfg(any(test, feature = "test-support"))]
    async fn login_required_route_inner(
        &self,
        route: ConnectionMode,
        input: LoginInput,
        login: Option<&InteractiveLoginHandle>,
    ) -> Result<CallerPinned<UserProfile>> {
        if let Some(login) = login {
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
        if let Some(login) = login {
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
                    login.is_none_or(InteractiveLoginHandle::is_active)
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
        let generation = self.begin_explicit_login_diagnostics(login)?;
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        self.reset_campus_preference_for_login(&input.username);
        if login.is_some() {
            self.clear_interactive_state().await;
        } else {
            self.clear_interactive_context().await;
        }
        let cancellation = self.interactive.cancellation.token();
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
            let outcome = self
                .login_route_with_attempt(route, single, generation, login, &shared_attempt)
                .await;
            // 注销期间不能让原登录操作在另一条路线上重新取得新代次。
            if cancellation.is_cancelled() {
                return Err(UbaaError::replaced_session());
            }
            match outcome {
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

    /// 清理本地会话后在后台尽力注销远端。
    ///
    /// # Errors
    /// 本地会话已被替换或清理失败。
    pub async fn logout(&self) -> Result<()> {
        self.prepare_logout().finish(None).await
    }

    /// 命令行退出运行时前等待两条路线完成远端注销，合计最多两秒。
    ///
    /// # Errors
    /// 本地会话已被替换或清理失败。
    pub async fn logout_and_wait(&self) -> Result<()> {
        let logout = self.prepare_logout();
        // CLI 已发布撤销代次，仍须持该代次完成资料清理和命令结果交付。
        let cleanup = self.account_fence();
        self.logout_local(cleanup.as_ref()).await?;
        logout.send().await;
        Ok(())
    }

    /// 宿主撤销原账号前保存注销所需的请求头。只有本地清理成功后才能发送。
    #[must_use]
    pub fn prepare_logout(&self) -> PendingLogout<'_> {
        let requests = self
            .active_routes()
            .into_iter()
            .filter_map(|route| {
                let runtime = self.runtime_for(route);
                let url = runtime.url(crate::upstream::SSO_LOGOUT_URL).ok()?;
                let now = runtime.now();
                let cookie = zeroize::Zeroizing::new(
                    runtime
                        .with_jar_write(|jar| jar.cookie_header(&url, now))
                        .ok()?,
                );
                (!cookie.is_empty()).then_some((runtime, url, cookie))
            })
            .collect();
        PendingLogout {
            client: self,
            requests,
        }
    }

    async fn logout_local(&self, cleanup: Option<&super::AccountFence>) -> Result<()> {
        self.raw_diagnostics.end_local_session();
        let shared = self.account_fence();
        super::AccountFence::check_delivery(shared.as_ref())?;
        if let Some(cleanup) = cleanup
            && !shared
                .as_ref()
                .is_some_and(|current| current.same_scope(cleanup))
        {
            return Err(UbaaError::shared_account_conflict());
        }
        self.guard_latest_session_ownership()?;
        let cache_result = self.deactivate_bound_repository();
        if cleanup.is_none()
            && let Some(previous) = &shared
        {
            previous.revoke();
        }
        self.interactive.cancellation.cancel();
        self.auth_tree.cancel_l0b();
        self.reset_interactive_state().await;
        // 只与本地持久化互斥。旧请求由账号或路线代次撤销唤醒，无需等待网络锁。
        let (ticket_result, session_result) = {
            let _direct = self
                .direct_state
                .session_store_lock
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            let _webvpn = self
                .webvpn_state
                .session_store_lock
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            super::AccountFence::check_delivery(cleanup)?;
            self.clear_runtime_memory();
            for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                if let Ok(mut workflow) = self.auth_tree.l1_gate(route).workflow.try_lock() {
                    workflow.clear();
                }
            }
            let ticket = self.auth_tree.ibuaa.clear_now();
            let revisions = self.sessions.clear_both();
            if let Ok(revisions) = &revisions {
                self.direct_state.set_session_revision(revisions.direct);
                self.webvpn_state.set_session_revision(revisions.webvpn);
            }
            (ticket, revisions)
        };
        // 云打印初始化会持有此锁核验会话版本，须先释放两条路线的存储锁。
        *self
            .cloud_print
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        // 候选登录只清空内存槽位，未经过主会话落盘时的业务缓存撤销。
        if session_result?.candidate {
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
        }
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

fn failed_route(route: ConnectionMode, error: &UbaaError) -> RouteLoginResult {
    RouteLoginResult {
        route,
        state: RouteLoginState::Failed,
        error: Some(safe_error(error)),
    }
}

pub(super) fn safe_error(error: &UbaaError) -> SafeError {
    SafeError {
        context: Some(error.diagnostic().clone()),
        diagnostic: error.auth_diagnostic(),
        code: error.code,
        kind: error.kind,
        retryable: error.facade_retryable(),
        message: error.message.clone(),
    }
}

type LogoutRequest = (
    crate::runtime::ClientRuntime,
    String,
    zeroize::Zeroizing<String>,
);

/// 仅用于本次注销的路线快照，不向宿主暴露 Cookie。
pub struct PendingLogout<'a> {
    client: &'a UbaaClient,
    requests: Vec<LogoutRequest>,
}

impl PendingLogout<'_> {
    /// 在宿主临时清理许可下注销，网络请求独立于本地清理。
    ///
    /// # Errors
    /// 许可失效、会话已替换或本地清理失败。
    pub async fn finish(self, cleanup: Option<&super::AccountFence>) -> Result<()> {
        self.client.logout_local(cleanup).await?;
        if !self.requests.is_empty() {
            tokio::spawn(self.send());
        }
        Ok(())
    }

    fn send(self) -> impl Future<Output = ()> + Send + 'static {
        let requests = self.requests;
        async move {
            let sends = requests
                .into_iter()
                .map(|(runtime, url, cookie)| async move {
                    if runtime
                        .check_update_gate_async(super::operation_control::check)
                        .await
                        .is_err()
                    {
                        return;
                    }
                    let request =
                        crate::ports::HttpRequest::get(url).with_header("Cookie", cookie.as_str());
                    let _ = runtime
                        .transport()
                        .execute_write_checked(request, &|| {
                            runtime.check_update_gate(super::operation_control::check)
                        })
                        .await;
                });
            let _ = tokio::time::timeout(
                std::time::Duration::from_secs(2),
                futures_util::future::join_all(sends),
            )
            .await;
        }
    }
}

#[cfg(test)]
#[tokio::test]
async fn 注销时登录锁被占用也不能复用旧表单() {
    use crate::facade::testing::{
        FileSessionStore, FnTransport, HttpMethod, HttpRequest, HttpResponse, PanicTransport,
        TestProbe,
    };
    let root = ubaa_test_support::test_temp_dir("expired_form").unwrap();
    let requests = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sent = requests.clone();
    let transport = FnTransport(move |request: HttpRequest| {
        sent.lock().unwrap().push(request.method);
        Ok(HttpResponse::new(
            200,
            request.url,
            br#"<form id="fm1"><input type="hidden" name="execution" value="fixture"></form>"#
                .to_vec(),
        ))
    });
    let route = ConnectionMode::Direct;
    let client = UbaaClient::with_routing(
        transport,
        PanicTransport,
        FileSessionStore::new(&root).unwrap(),
        Some(route),
        TestProbe::Never,
    )
    .unwrap();
    let mut workflow = client.auth_tree.l1_gate(route).workflow.lock().await;
    workflow
        .prepare_login(&mut client.runtime_for(route))
        .await
        .unwrap();
    client.logout().await.unwrap();
    let input = LoginInput {
        username: "fixture".into(),
        password: crate::domain::SecretValue::new("fixture"),
    };
    let _ = workflow.login(&mut client.runtime_for(route), input).await;
    assert_eq!(
        &requests.lock().unwrap()[..2],
        &[HttpMethod::Get, HttpMethod::Get]
    );
}
