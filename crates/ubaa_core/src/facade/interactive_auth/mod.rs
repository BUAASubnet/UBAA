//! 与普通序列化登录合同隔离的当前页面交互流程（全部 `&self`）。

use crate::auth::captcha_image as image;
mod quiet;
pub(crate) mod state;

use super::UbaaClient;
use crate::auth::interactive::{InteractivePreparation, InteractiveSubmission};
use crate::domain::{
    CaptchaAnswer, CaptchaChallenge, CaptchaFrame, ConnectionMode, DualLoginInput,
    InteractiveLoginCancellation, InteractiveLoginHandle, InteractiveLoginOutcome,
    InteractiveRouteState, LoginInput, LoginOutcome, RouteLoginResult, RouteLoginState,
    RoutePolicy, UserProfile, invalid_interaction,
};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use state::{
    InteractiveContext, PendingCaptcha, PendingLoginDiagnostics, StoredRoute, route_at,
    route_index, safe_interactive_error,
};
use std::sync::Arc;

enum LoginPurpose {
    Login(Option<ConnectionMode>),
    Recover(ConnectionMode),
}

impl UbaaClient {
    /// 返回可绕过网络锁立即撤销当前交互的控制柄。
    #[must_use]
    pub fn interactive_login_cancellation(&self) -> InteractiveLoginCancellation {
        self.interactive.cancellation.clone()
    }

    /// 用户明确开始一次新手动登录；先原子清旧账号本地槽位，再独立准备两路。
    ///
    /// # Errors
    /// 网络、认证作用域冲突或准备交互页失败时返回错误。
    #[cfg(any(test, feature = "test-support"))]
    pub async fn prepare_interactive_login(
        &self,
        username: String,
    ) -> Result<InteractiveLoginOutcome> {
        *self
            .verified_login
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        let login = self.interactive.cancellation.begin(&username)?;
        self.prepare_interactive_login_for(&login).await
    }

    /// 准备已同步登记的页面意图；适用于需要排队获取 Core 的宿主。
    ///
    /// # Errors
    /// 交互句柄失效或路线准备失败时返回错误。
    pub async fn prepare_interactive_login_for(
        &self,
        login: &InteractiveLoginHandle,
    ) -> Result<InteractiveLoginOutcome> {
        self.prepare_interactive_routes(login, LoginPurpose::Login(None), true)
            .await
    }

    async fn prepare_interactive_routes(
        &self,
        login: &InteractiveLoginHandle,
        purpose: LoginPurpose,
        prepare_sso: bool,
    ) -> Result<InteractiveLoginOutcome> {
        let previous_generation = self.raw_diagnostics.generation();
        login.ensure_owner(&self.interactive.cancellation)?;
        *self
            .verified_login
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.check_school_requests()?;
        login.claim_preparation()?;
        let diagnostic_generation = self
            .raw_diagnostics
            .begin_interactive(previous_generation, || login.is_active());
        self.guard_latest_session_ownership()?;
        let changing_account = self.login_changes_account(login.username());
        let required_route = match purpose {
            LoginPurpose::Login(route) => {
                self.reset_campus_preference_for_login(login.username());
                route
            }
            LoginPurpose::Recover(route) => {
                // 冷启动时路线可能还没有 account_name，同号补验以绑定的账号为准。
                self.check_recovery_owner(login)?;
                Some(route)
            }
        };
        {
            let mut inner = self.interactive.lock_inner();
            inner.context = None;
            inner.current_login = None;
            inner.pending_diagnostics = None;
            inner.current_login = Some(login.clone());
        }
        let in_place = !changing_account && self.account_fence().is_some();
        if changing_account {
            self.clear_account_for_login().await?;
        } else if !in_place {
            self.clear_login_routes()?;
        }

        let mut context = InteractiveContext {
            login: login.clone(),
            diagnostic_generation,
            routes: std::array::from_fn(|_| StoredRoute::default()),
            required_route,
            keep_route_policy: false,
        };
        if in_place {
            for route in &mut context.routes {
                route.cookies = Some(crate::session::CookieJar::default());
            }
        }
        let mut frames = [None, None];
        for (index, frame) in frames.iter_mut().enumerate() {
            if required_route.is_some_and(|route| route != route_at(index)) {
                continue;
            }
            self.ensure_interactive_active(&context.login)?;
            if prepare_sso {
                *frame = self.prepare_interactive_route(&mut context, index).await?;
            } else {
                context.routes[index].state = InteractiveRouteState::Prepared;
            }
        }
        self.finish_interactive(context, frames)
    }

    /// 只向未完成的普通路线或带本路线有效答案的挑战提交；不缓存密码。
    ///
    /// # Errors
    /// 交互已取消、输入无效或登录提交失败时返回错误。
    pub async fn submit_interactive_login(
        &self,
        login: &InteractiveLoginHandle,
        input: DualLoginInput,
        answers: Vec<CaptchaAnswer>,
    ) -> Result<InteractiveLoginOutcome> {
        self.ensure_interactive(login)?;
        self.check_school_requests()?;
        if input.username.trim() != login.username() || input.password.expose_secret().is_empty() {
            return Err(invalid_interaction());
        }
        let mut supplied = self.collect_interactive_answers(login, answers)?;
        let mut context = self
            .interactive
            .lock_inner()
            .context
            .take()
            .ok_or_else(invalid_interaction)?;
        let mut frames = [None, None];
        for (index, frame) in frames.iter_mut().enumerate() {
            self.ensure_interactive_active(login)?;
            let credentials = LoginInput {
                username: input.username.trim().to_owned(),
                password: input.password.clone(),
            };
            match context.routes[index].state {
                InteractiveRouteState::Prepared => {
                    self.submit_prepared_route(&mut context, login, index, credentials)
                        .await?;
                }
                InteractiveRouteState::CaptchaRequired => {
                    if let Some(answer) = supplied[index]
                        .take()
                        .filter(|value| !value.answer.expose_secret().trim().is_empty())
                    {
                        *frame = self
                            .submit_captcha_route(&mut context, login, index, credentials, answer)
                            .await?;
                    }
                }
                InteractiveRouteState::Ready | InteractiveRouteState::Failed => {}
            }
        }
        self.finish_interactive(context, frames)
    }

    async fn submit_captcha_route(
        &self,
        context: &mut InteractiveContext,
        login: &InteractiveLoginHandle,
        index: usize,
        credentials: LoginInput,
        answer: CaptchaAnswer,
    ) -> Result<Option<CaptchaFrame>> {
        let route = route_at(index);
        let pending = context.routes[index]
            .pending
            .take()
            .ok_or_else(invalid_interaction)?;
        let clock_now = self.interactive.now();
        if let Err(error) = pending.handle.ensure(login, route, clock_now) {
            pending.handle.consume();
            context.routes[index].error = Some(safe_interactive_error(
                &error.with_auth_reason(crate::error::AuthReason::CaptchaExpired),
            ));
            return Ok(None);
        }
        pending.handle.consume();
        let clock = Arc::clone(
            &self
                .interactive
                .clock
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner),
        );
        let mut runtime = self.interactive_route_runtime(route, &context.routes[index]);
        let attempt = context.route_diagnostics(index, &mut runtime);
        runtime.set_interactive_login_scope(Some(login.clone()));
        let mut auth = self.auth_tree.l1_gate(route).workflow.lock().await;
        let result = attempt
            .scope(auth.submit_image_answer(
                &mut runtime,
                credentials,
                &pending.page,
                answer.answer.expose_secret(),
                || pending.handle.ensure_scope(login, route, clock()),
            ))
            .await
            .map_err(|error| error.with_auth_stage(crate::error::AuthStage::Captcha));
        drop(auth);
        Self::remember_interactive_cookies(&mut context.routes[index], &runtime);
        drop(runtime);
        self.ensure_interactive_active(login)?;
        match result {
            Ok(InteractiveSubmission::Complete(profile)) => {
                self.record_interactive_profile(context, index, profile)
                    .await?;
                Ok(None)
            }
            Ok(InteractiveSubmission::Rejected(page)) => {
                context.fail_route_diagnostics(index, None);
                let frame = self
                    .apply_interactive_preparation(
                        context,
                        index,
                        InteractivePreparation::Image(page),
                    )
                    .await?;
                if context.routes[index].error.is_none() {
                    context.routes[index].error = Some(safe_interactive_error(
                        &UbaaError::authentication_required("登录验证未通过")
                            .with_auth_reason(crate::error::AuthReason::VerificationIncomplete),
                    ));
                }
                Ok(frame)
            }
            Err(error) => {
                context.fail_route_diagnostics(index, Some(&error));
                context.routes[index].error = Some(safe_interactive_error(&error));
                Ok(None)
            }
        }
    }

    async fn submit_prepared_route(
        &self,
        context: &mut InteractiveContext,
        login: &InteractiveLoginHandle,
        index: usize,
        credentials: LoginInput,
    ) -> Result<()> {
        let route = route_at(index);
        let mut runtime = self.interactive_route_runtime(route, &context.routes[index]);
        let attempt = context.route_diagnostics(index, &mut runtime);
        runtime.set_interactive_login_scope(Some(login.clone()));
        let mut auth = self.auth_tree.l1_gate(route).workflow.lock().await;
        let result = attempt
            .scope(auth.login(&mut runtime, credentials))
            .await
            .map_err(|error| error.with_auth_stage(crate::error::AuthStage::Submission));
        drop(auth);
        Self::remember_interactive_cookies(&mut context.routes[index], &runtime);
        drop(runtime);
        self.ensure_interactive_active(login)?;
        match result {
            Ok(profile) => {
                self.record_interactive_profile(context, index, profile)
                    .await?;
            }
            Err(error) => {
                context.fail_route_diagnostics(index, Some(&error));
                context.routes[index].state = InteractiveRouteState::Failed;
                context.routes[index].error = Some(safe_interactive_error(&error));
            }
        }
        Ok(())
    }

    fn collect_interactive_answers(
        &self,
        login: &InteractiveLoginHandle,
        answers: Vec<CaptchaAnswer>,
    ) -> Result<[Option<CaptchaAnswer>; 2]> {
        let inner = self.interactive.lock_inner();
        let context = inner.context.as_ref().ok_or_else(invalid_interaction)?;
        let now = self.interactive.now();
        let mut supplied: [Option<CaptchaAnswer>; 2] = [None, None];
        for answer in answers {
            let index = route_index(answer.challenge.route());
            answer.challenge.ensure(login, route_at(index), now)?;
            let pending = context.routes[index]
                .pending
                .as_ref()
                .ok_or_else(invalid_interaction)?;
            if supplied[index].is_some() || !pending.handle.same(&answer.challenge) {
                return Err(invalid_interaction());
            }
            supplied[index] = Some(answer);
        }
        Ok(supplied)
    }

    /// 点击刷新仅重跑当前路线的已证 GET，不保留旧答案或重发凭据。
    ///
    /// # Errors
    /// 交互已失效、路线状态不可刷新或获取验证码失败时返回错误。
    pub async fn refresh_interactive_captcha(
        &self,
        login: &InteractiveLoginHandle,
        route: ConnectionMode,
    ) -> Result<InteractiveLoginOutcome> {
        self.ensure_interactive(login)?;
        self.check_school_requests()?;
        let index = route_index(route);
        let mut context = {
            let mut inner = self.interactive.lock_inner();
            if inner
                .context
                .as_ref()
                .ok_or_else(invalid_interaction)?
                .routes[index]
                .state
                == InteractiveRouteState::Ready
            {
                return Err(invalid_interaction());
            }
            inner.context.take().ok_or_else(invalid_interaction)?
        };
        if let Some(old) = context.routes[index].pending.take() {
            old.handle.consume();
        }
        let mut frames = [None, None];
        frames[index] = self.prepare_interactive_route(&mut context, index).await?;
        self.finish_interactive(context, frames)
    }

    /// 用户明确选择就绪路线后结束交互（v2 保持纯 `Auto` 软路由）。
    ///
    /// # Errors
    /// 所选路线未就绪或写入会话状态失败时返回错误。
    pub async fn continue_interactive_login(
        &self,
        login: &InteractiveLoginHandle,
        selected_route: ConnectionMode,
        pin_ready_route: bool,
    ) -> Result<LoginOutcome> {
        let outcome = self
            .continue_interactive_login_for_host(login, selected_route, pin_ready_route)
            .await?;
        self.finish_interactive_login_diagnostics(login, true).await;
        Ok(outcome)
    }

    /// 结束路线验证，将显式登录的诊断保留到宿主接纳账号为止。
    ///
    /// # Errors
    /// 交互句柄失效或路线状态不满足结束条件时返回错误。
    pub async fn continue_interactive_login_for_host(
        &self,
        login: &InteractiveLoginHandle,
        selected_route: ConnectionMode,
        pin_ready_route: bool,
    ) -> Result<LoginOutcome> {
        let result = self
            .continue_interactive_route(login, selected_route, pin_ready_route)
            .await;
        if result.is_err() {
            let mut inner = self.interactive.lock_inner();
            if let Some(context) = inner.context.as_mut()
                && context.login.same(login)
                && !context.keep_route_policy
            {
                for route in &mut context.routes {
                    route.diagnostics = None;
                }
            }
        }
        result
    }

    async fn continue_interactive_route(
        &self,
        login: &InteractiveLoginHandle,
        selected_route: ConnectionMode,
        pin_ready_route: bool,
    ) -> Result<LoginOutcome> {
        self.ensure_interactive(login)?;
        let keep_route_policy = {
            let inner = self.interactive.lock_inner();
            let context = inner.context.as_ref().ok_or_else(invalid_interaction)?;
            if context.routes[route_index(selected_route)].state != InteractiveRouteState::Ready
                || !self.active_routes().contains(&selected_route)
            {
                return Err(invalid_interaction());
            }
            context.keep_route_policy
        };
        if self.default_route_policy() == RoutePolicy::Auto && !keep_route_policy {
            let resolution = self
                .resolve_operation(super::types::Operation::Authentication)
                .await
                .map_err(|failure| failure.error)?;
            if !pin_ready_route
                && resolution.resolution.diagnostic.network
                    == crate::connection::NetworkState::Campus
                && selected_route != ConnectionMode::Direct
            {
                return Err(UbaaError::authentication_required(
                    "当前校园网需要的直连路线尚未完成认证",
                ));
            }
        }
        self.ensure_interactive_active(login)?;
        let (state, keep_route_policy, context) = {
            let mut inner = self.interactive.lock_inner();
            let now = self.interactive.now();
            let context = inner.context.as_ref().ok_or_else(invalid_interaction)?;
            if context.routes[route_index(selected_route)].state != InteractiveRouteState::Ready
                || !self.active_routes().contains(&selected_route)
            {
                return Err(invalid_interaction());
            }
            let state = context.outcome([None, None], now);
            let keep = context.keep_route_policy;
            let context = inner.context.take().ok_or_else(invalid_interaction)?;
            (state, keep, context)
        };
        self.auth_tree.clear_l0_cooldown();
        self.auth_tree.remember_username(Some(login.username()));
        let outcome = LoginOutcome {
            readiness: state.readiness,
            routes: state.routes.map(|route| RouteLoginResult {
                route: route.route,
                state: if route.state == InteractiveRouteState::Ready {
                    RouteLoginState::Ready
                } else {
                    RouteLoginState::Failed
                },
                error: route.error,
            }),
            profile: state.profile,
        };
        if keep_route_policy {
            self.clear_interactive_context().await;
        } else {
            for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                self.auth_tree.l1_gate(route).workflow.lock().await.clear();
            }
            self.interactive.lock_inner().pending_diagnostics =
                Some(Box::new(PendingLoginDiagnostics {
                    generation: context.diagnostic_generation,
                    routes: context
                        .routes
                        .map(|route| route.profile.map(|profile| (profile, route.diagnostics))),
                }));
        }
        self.events.emit(crate::events::CoreEvent::SessionChanged {
            route: None,
            authenticated: true,
        });
        Ok(outcome)
    }

    /// 宿主激活账号后，仅接纳与该身份一致的登录记录。
    pub async fn confirm_pending_login_diagnostics(&self, expected_identity: &str) {
        let (login, matches) = {
            let inner = self.interactive.lock_inner();
            let (Some(login), Some(pending)) = (&inner.current_login, &inner.pending_diagnostics)
            else {
                return;
            };
            let matches = pending.routes.iter().flatten().any(|(profile, _)| {
                super::verified_identity::login_identity(profile, expected_identity).is_some()
            });
            (login.clone(), matches)
        };
        self.finish_interactive_login_diagnostics(&login, matches)
            .await;
    }

    /// 放弃宿主尚未接纳的交互登录记录。
    pub async fn discard_pending_login_diagnostics(&self) {
        let login = self.interactive.lock_inner().current_login.clone();
        if let Some(login) = login {
            self.finish_interactive_login_diagnostics(&login, false)
                .await;
        }
    }

    /// 只有仍有效的宿主登录句柄能确认对应的显式登录记录。
    #[allow(clippy::unused_async)]
    pub async fn finish_interactive_login_diagnostics(
        &self,
        login: &InteractiveLoginHandle,
        accepted: bool,
    ) {
        let pending = {
            let mut inner = self.interactive.lock_inner();
            if !inner
                .current_login
                .as_ref()
                .is_some_and(|current| current.same(login))
            {
                return;
            }
            let Some(pending) = inner.pending_diagnostics.take() else {
                return;
            };
            inner.current_login = None;
            pending
        };
        if accepted
            && login.is_active()
            && self
                .open_call(ConnectionMode::Direct, false)
                .ensure_session_revision()
                .is_ok()
            && self
                .open_call(ConnectionMode::WebVpn, false)
                .ensure_session_revision()
                .is_ok()
            && self
                .raw_diagnostics
                .accept_interactive(pending.generation, || login.is_active())
        {
            for (index, route) in pending.routes.into_iter().enumerate() {
                let mut runtime = self.open_call(route_at(index), false);
                if let Some((profile, attempt)) = route
                    && runtime.has_local_session()
                {
                    let attempt = attempt
                        .unwrap_or_else(|| runtime.diagnostics().pending(pending.generation));
                    runtime.confirm_diagnostic_identity(attempt, &profile, || login.is_active());
                }
            }
        } else {
            drop(pending);
            if !accepted || !login.is_active() {
                self.discard_candidate();
            }
            self.raw_diagnostics.discard_interactive();
        }
        login.revoke_if_current();
    }

    fn ensure_interactive(&self, login: &InteractiveLoginHandle) -> Result<()> {
        login.ensure_owner(&self.interactive.cancellation)?;
        let inner = self.interactive.lock_inner();
        let current = inner.context.as_ref().ok_or_else(invalid_interaction)?;
        if !current.login.same(login) {
            return Err(invalid_interaction());
        }
        drop(inner);
        self.guard_latest_session_ownership()?;
        login.ensure_active()
    }

    async fn prepare_interactive_route(
        &self,
        context: &mut InteractiveContext,
        index: usize,
    ) -> Result<Option<CaptchaFrame>> {
        let route = route_at(index);
        let login = context.login.clone();
        let mut runtime = self.interactive_route_runtime(route, &context.routes[index]);
        let attempt = context.route_diagnostics(index, &mut runtime);
        runtime.set_interactive_login_scope(Some(login));
        let mut auth = self.auth_tree.l1_gate(route).workflow.lock().await;
        let result = attempt
            .scope(auth.prepare_interactive(&mut runtime))
            .await
            .map_err(|error| error.with_auth_stage(crate::error::AuthStage::LoginPage));
        drop(auth);
        Self::remember_interactive_cookies(&mut context.routes[index], &runtime);
        drop(runtime);
        self.ensure_interactive_active(&context.login)?;
        match result {
            Ok(page) => {
                self.apply_interactive_preparation(context, index, page)
                    .await
            }
            Err(error) => {
                context.fail_route_diagnostics(index, Some(&error));
                if context.routes[index].state != InteractiveRouteState::CaptchaRequired {
                    context.routes[index].state = InteractiveRouteState::Failed;
                }
                context.routes[index].error = Some(safe_interactive_error(&error));
                Ok(None)
            }
        }
    }

    async fn apply_interactive_preparation(
        &self,
        context: &mut InteractiveContext,
        index: usize,
        page: InteractivePreparation,
    ) -> Result<Option<CaptchaFrame>> {
        context.routes[index].error = None;
        context.routes[index].pending = None;
        match page {
            InteractivePreparation::Plain => {
                context.routes[index].state = InteractiveRouteState::Prepared;
            }
            InteractivePreparation::Ready(profile) => {
                self.record_interactive_profile(context, index, profile)
                    .await?;
            }
            InteractivePreparation::Image(page) => {
                context.routes[index].state = InteractiveRouteState::CaptchaRequired;
                let (challenge_id, now) = {
                    let mut inner = self.interactive.lock_inner();
                    inner.next_challenge += 1;
                    (inner.next_challenge, self.interactive.now())
                };
                let handle = CaptchaChallenge::new(
                    context.login.clone(),
                    route_at(index),
                    challenge_id,
                    now,
                );
                let login = context.login.clone();
                let mut runtime =
                    self.interactive_route_runtime(route_at(index), &context.routes[index]);
                let attempt = context.route_diagnostics(index, &mut runtime);
                runtime.set_interactive_login_scope(Some(login));
                let result = attempt
                    .scope(image::fetch_captcha_frame(&mut runtime, &page.id))
                    .await
                    .map_err(|error| error.with_auth_stage(crate::error::AuthStage::Captcha));
                Self::remember_interactive_cookies(&mut context.routes[index], &runtime);
                drop(runtime);
                self.ensure_interactive_active(&context.login)?;
                match result {
                    Ok(frame) => {
                        let now = self.interactive.now();
                        if let Err(error) = handle.ensure(&context.login, route_at(index), now) {
                            handle.consume();
                            context.fail_route_diagnostics(index, None);
                            context.routes[index].error = Some(safe_interactive_error(
                                &error.with_auth_reason(crate::error::AuthReason::CaptchaExpired),
                            ));
                            return Ok(None);
                        }
                        context.routes[index].pending = Some(PendingCaptcha { handle, page });
                        return Ok(Some(frame));
                    }
                    Err(error) => {
                        handle.consume();
                        context.fail_route_diagnostics(index, None);
                        context.routes[index].error = Some(safe_interactive_error(&error));
                    }
                }
            }
        }
        Ok(None)
    }

    fn interactive_route_runtime(
        &self,
        route: ConnectionMode,
        stored: &StoredRoute,
    ) -> crate::runtime::ClientRuntime {
        let runtime = self.open_call(route, false);
        if let Some(cookies) = &stored.cookies {
            let runtime = runtime.fork_with_cookie_filter(|_| false);
            runtime.with_jar_write(|jar| jar.clone_from(cookies));
            runtime
        } else {
            runtime
        }
    }

    fn remember_interactive_cookies(
        stored: &mut StoredRoute,
        runtime: &crate::runtime::ClientRuntime,
    ) {
        if let Some(cookies) = &mut stored.cookies {
            runtime.with_jar_read(|jar| cookies.clone_from(jar));
        }
    }

    async fn record_interactive_profile(
        &self,
        context: &mut InteractiveContext,
        index: usize,
        profile: UserProfile,
    ) -> Result<()> {
        let username = context.login.username();
        let established = context
            .routes
            .iter()
            .filter_map(|route| route.profile.as_ref())
            .find_map(|profile| super::verified_identity::login_identity(profile, username));
        if super::verified_identity::compatible_login_identity(
            &profile,
            username,
            established.as_deref(),
        )
        .is_none()
        {
            context.routes[index].diagnostics = None;
            let route = route_at(index);
            let mut runtime = self.open_call(route, false);
            let mut auth = self.auth_tree.l1_gate(route).workflow.lock().await;
            runtime.clear_with(|| auth.clear())?;
            context.routes[index].state = InteractiveRouteState::Failed;
            context.routes[index].error = Some(safe_interactive_error(
                &UbaaError::new(
                    ErrorCode::UpstreamChanged,
                    ErrorKind::Upstream,
                    false,
                    "认证资料与当前账号不一致",
                )
                .with_auth_reason(crate::error::AuthReason::IdentityMismatch),
            ));
            return Ok(());
        }
        if context.keep_route_policy
            && let Some(attempt) = context.routes[index].diagnostics.take()
        {
            let mut runtime = self.open_call(route_at(index), false);
            runtime.confirm_diagnostic_identity(attempt, &profile, || context.login.is_active());
        }
        self.auth_tree.l1_gate(route_at(index)).bump_gen();
        context.routes[index].state = InteractiveRouteState::Ready;
        context.routes[index].pending = None;
        context.routes[index].error = None;
        context.routes[index].profile = Some(profile);
        Ok(())
    }

    fn finish_interactive(
        &self,
        mut context: InteractiveContext,
        mut frames: [Option<CaptchaFrame>; 2],
    ) -> Result<InteractiveLoginOutcome> {
        self.guard_latest_session_ownership()?;
        context.login.ensure_owner(&self.interactive.cancellation)?;
        let now = self.interactive.now();
        for (index, stored) in context.routes.iter_mut().enumerate() {
            if stored.pending.as_ref().is_some_and(|pending| {
                pending
                    .handle
                    .ensure(&context.login, route_at(index), now)
                    .is_err()
            }) {
                stored.diagnostics = None;
                if let Some(pending) = stored.pending.take() {
                    pending.handle.consume();
                }
                frames[index] = None;
                stored.error = Some(safe_interactive_error(
                    &invalid_interaction()
                        .with_auth_reason(crate::error::AuthReason::CaptchaExpired),
                ));
            }
        }
        let outcome = context.outcome(frames, now);
        self.interactive.lock_inner().context = Some(context);
        Ok(outcome)
    }

    pub(super) async fn clear_interactive_context(&self) {
        self.interactive.cancellation.cancel();
        self.auth_tree.cancel_l0b();
        self.clear_interactive_state().await;
    }

    pub(super) async fn clear_interactive_state(&self) {
        if self.reset_interactive_state() {
            for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                self.auth_tree.l1_gate(route).workflow.lock().await.clear();
            }
        }
    }

    pub(super) fn reset_interactive_state(&self) -> bool {
        *self
            .verified_login
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        let cleared = {
            let mut inner = self.interactive.lock_inner();
            inner.pending_diagnostics = None;
            let had_login = inner.current_login.take().is_some();
            inner.context.take().is_some() || had_login
        };
        if cleared {
            self.raw_diagnostics.discard_interactive();
        }
        cleared
    }

    /// 在空闲或异步返回后释放已经撤销的 Core 准备状态；不发网络请求。
    pub fn discard_cancelled_interactive_login(&self) {
        let should_clear = {
            let mut inner = self.interactive.lock_inner();
            let cancelled = inner
                .current_login
                .as_ref()
                .is_some_and(|login| !login.is_active());
            if cancelled {
                inner.pending_diagnostics = None;
                inner.current_login = None;
                inner.context = None;
            }
            cancelled
        };
        if should_clear {
            self.discard_candidate();
            let _ = self.guard_latest_session_ownership();
            self.raw_diagnostics.discard_interactive();
            for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                if let Ok(mut wf) = self.auth_tree.l1_gate(route).workflow.try_lock() {
                    wf.clear();
                }
            }
        }
    }

    fn discard_candidate(&self) {
        if let Ok(true) = self.sessions.discard_candidate() {
            self.clear_runtime_memory();
            self.auth_tree.ibuaa.reset_scope(None);
            for route in [&self.direct_state, &self.webvpn_state] {
                if let Err(error) = route.rehydrate_from_store() {
                    tracing::warn!(code=?error.code,"无法恢复原会话状态");
                }
            }
        }
    }

    fn ensure_interactive_active(&self, login: &InteractiveLoginHandle) -> Result<()> {
        let result = login.ensure_active();
        self.discard_cancelled_interactive_login();
        result
    }

    /// 测试专用单调时钟注入，生产构造器始终使用 Instant。
    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn set_interactive_clock(&self, clock: Arc<dyn Fn() -> std::time::Instant + Send + Sync>) {
        *self
            .interactive
            .clock
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = clock;
    }
}

#[cfg(test)]
mod candidate_tests {
    use super::*;
    use crate::facade::testing::{MemorySessionStore, PanicTransport, TestProbe};
    use crate::session::{RouteSessionSnapshot, SessionSnapshot, StoredCookie};

    #[tokio::test]
    async fn 后台隔离客户端不能借用前台的按需补验入口() {
        use crate::facade::{AccountFence, ClientOptions, RecoveryTarget, RuntimeMode};
        let client = UbaaClient::with_test_options(
            PanicTransport,
            PanicTransport,
            TestProbe::Never,
            ClientOptions {
                mode: RuntimeMode::BackgroundIsolated,
                ..Default::default()
            },
        )
        .unwrap();
        client.bind_account_fence_with_diagnostics(
            Some(AccountFence::new(1)),
            Some("fixture-a".into()),
        );
        let login = client
            .interactive_login_cancellation()
            .begin("fixture-a")
            .unwrap();
        assert!(
            client
                .prepare_quiet_recovery_for(&login, RecoveryTarget::Exam)
                .await
                .is_err()
        );
    }

    #[test]
    fn 重复开始候选登录成功且取消候选恢复路线内存状态() {
        let mut cookie = StoredCookie::fixture("SESSION", "live-direct");
        cookie.domain = "sso.buaa.edu.cn".into();
        let live_route = RouteSessionSnapshot {
            cookies: vec![cookie],
            authenticated_at: 100,
            last_activity: 200,
        };
        let store = MemorySessionStore::from_snapshot(SessionSnapshot {
            revision: 1,
            direct_revision: 1,
            direct: Some(live_route.clone()),
            ..Default::default()
        });
        let client = UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            store,
            None,
            TestProbe::Never,
        )
        .unwrap();
        assert!(client.direct_state.has_local_session());
        assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);

        // 连续调用两次 begin_login_candidate（模拟验证码失败后重试）不得报 session_conflict。
        client.begin_login_candidate().unwrap();
        assert!(!client.direct_state.has_local_session());
        client.begin_login_candidate().unwrap();
        assert!(!client.direct_state.has_local_session());

        // 取消候选后，原 live 会话的认证状态、Cookie 与版本都应完整恢复。
        client.discard_candidate();
        assert!(client.direct_state.has_local_session());
        assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);
        assert_eq!(client.direct_state.current_session_revision(), 1);
        let header = client
            .runtime_for(ConnectionMode::Direct)
            .with_jar_write(|jar| {
                jar.cookie_header(
                    "https://sso.buaa.edu.cn/login",
                    std::time::SystemTime::UNIX_EPOCH,
                )
            })
            .unwrap();
        assert!(header.contains("SESSION=live-direct"));
    }
}
