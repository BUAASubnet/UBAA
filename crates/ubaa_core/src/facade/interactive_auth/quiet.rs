//! 普通登录状态下的单路线静默处理与恢复后的人工交接（全部 `&self`）。

use super::{
    CaptchaChallenge, CaptchaFrame, ConnectionMode, DualLoginInput, InteractiveContext,
    InteractiveLoginHandle, InteractiveLoginOutcome, InteractiveRouteState, LoginInput,
    PendingCaptcha, Result, StoredRoute, UbaaClient, invalid_interaction, route_at,
    safe_interactive_error,
};
use crate::auth::automatic::PendingManualCaptcha;
use crate::auth::ibuaa::{IbuaaCoordinator, SharedAttempt};
use crate::error::UbaaError;

impl UbaaClient {
    /// 校园网只准备 Direct，校外 Auto 准备两条独立路线。
    ///
    /// # Errors
    /// 交互句柄失效或路线准备失败时返回错误。
    pub async fn prepare_quiet_login_for(
        &self,
        login: &InteractiveLoginHandle,
    ) -> Result<InteractiveLoginOutcome> {
        login.ensure_owner(&self.interactive.cancellation)?;
        self.check_school_requests()?;
        let resolution = self
            .routing
            .select_initial_route(crate::routing::domains::RouteTarget::Authentication, false)
            .await
            .resolution;
        let background =
            self.direct_state.runtime_mode == crate::facade::RuntimeMode::BackgroundIsolated;
        let required = if !background
            && resolution.policy == crate::domain::RoutePolicy::Auto
            && resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
        {
            None
        } else {
            Some(resolution.mode)
        };
        let prepare_sso = !background && !self.auth_tree.ibuaa.enabled();
        self.prepare_interactive_routes(login, super::LoginPurpose::Login(required), prepare_sso)
            .await
    }

    /// 仅为已绑定账号准备指定只读业务需要的路线。保留另一路会话，不重放业务请求。
    ///
    /// # Errors
    /// 账号不一致、授权已撤销、选路或准备失败时返回错误。
    pub async fn prepare_quiet_recovery_for(
        &self,
        login: &InteractiveLoginHandle,
        target: crate::facade::RecoveryTarget,
    ) -> Result<InteractiveLoginOutcome> {
        login.ensure_owner(&self.interactive.cancellation)?;
        self.check_recovery_owner(login)?;
        self.check_school_requests()?;
        let resolution = crate::facade::read_recovery::resolve_read_target(self, target)
            .await
            .map_err(|failure| failure.error)?;
        self.prepare_interactive_routes(
            login,
            super::LoginPurpose::Recover(resolution.mode),
            !self.auth_tree.ibuaa.enabled(),
        )
        .await
    }

    pub(super) fn check_recovery_owner(&self, login: &InteractiveLoginHandle) -> Result<()> {
        if self.direct_state.runtime_mode != crate::facade::RuntimeMode::Foreground
            || !self.account_fence().is_some_and(|fence| {
                fence.can_restore() && fence.account_identity() == Some(login.username())
            })
            || self.login_changes_account(login.username())
        {
            return Err(invalid_interaction());
        }
        Ok(())
    }

    /// 在当前账号意图内完成有界自动认证，只将最终人工输入状态投影给宿主。
    ///
    /// # Errors
    /// 交互已失效、输入为空或登录提交失败时返回错误。
    pub async fn submit_quiet_login(
        &self,
        login: &InteractiveLoginHandle,
        input: DualLoginInput,
    ) -> Result<InteractiveLoginOutcome> {
        self.ensure_interactive(login)?;
        self.check_school_requests()?;
        if input.username.trim() != login.username() || input.password.expose_secret().is_empty() {
            return Err(invalid_interaction());
        }
        let mut context = self
            .interactive
            .lock_inner()
            .context
            .take()
            .ok_or_else(invalid_interaction)?;
        let mut frames = [None, None];
        let mut enabled = [false; 2];
        for (index, route) in context.routes.iter_mut().enumerate() {
            if route.automatic_attempted
                || !matches!(
                    route.state,
                    InteractiveRouteState::Prepared | InteractiveRouteState::CaptchaRequired
                )
            {
                continue;
            }
            route.automatic_attempted = true;
            if let Some(pending) = route.pending.take() {
                pending.handle.consume();
            }
            enabled[index] = true;
        }
        self.ensure_interactive_active(login)?;
        let [direct, webvpn] = &mut context.routes;
        let shared = SharedAttempt::default();
        let native = (&*self.auth_tree.ibuaa, &shared);

        let mut direct_rt = self.interactive_route_runtime(ConnectionMode::Direct, direct);
        direct_rt.set_interactive_login_scope(Some(login.clone()));
        let mut webvpn_rt = self.interactive_route_runtime(ConnectionMode::WebVpn, webvpn);
        webvpn_rt.set_interactive_login_scope(Some(login.clone()));
        let mut direct_auth = self
            .auth_tree
            .l1_gate(ConnectionMode::Direct)
            .workflow
            .lock()
            .await;
        let mut webvpn_auth = self
            .auth_tree
            .l1_gate(ConnectionMode::WebVpn)
            .workflow
            .lock()
            .await;

        self.auth_tree.configure_ocr(&mut direct_auth);
        self.auth_tree.configure_ocr(&mut webvpn_auth);
        let outcomes = tokio::try_join!(
            Box::pin(authenticate(
                &mut direct_rt,
                &mut direct_auth,
                native,
                &input,
                enabled[0].then_some(direct),
                context.diagnostic_generation,
            )),
            Box::pin(authenticate(
                &mut webvpn_rt,
                &mut webvpn_auth,
                native,
                &input,
                enabled[1].then_some(webvpn),
                context.diagnostic_generation,
            )),
        );
        Self::remember_interactive_cookies(direct, &direct_rt);
        Self::remember_interactive_cookies(webvpn, &webvpn_rt);
        drop((webvpn_auth, direct_auth, webvpn_rt, direct_rt));
        self.ensure_interactive_active(login)?;
        self.clear_on_session_conflict()?;
        let (direct, webvpn) = outcomes?;
        self.apply_quiet_login_outcomes(&mut context, [direct, webvpn], &mut frames)
            .await?;
        self.finish_interactive(context, frames)
    }

    async fn apply_quiet_login_outcomes(
        &self,
        context: &mut InteractiveContext,
        outcomes: [Option<(
            Result<crate::domain::UserProfile>,
            Option<PendingManualCaptcha>,
        )>; 2],
        frames: &mut [Option<CaptchaFrame>; 2],
    ) -> Result<()> {
        for (index, completed) in outcomes.into_iter().enumerate() {
            let Some((result, manual)) = completed else {
                continue;
            };
            match result {
                Ok(profile) => {
                    self.record_interactive_profile(context, index, profile)
                        .await?;
                }
                Err(error) if error.is_captcha_required() => {
                    let manual = manual.ok_or(error)?;
                    frames[index] = Some(self.adopt_manual_captcha(context, index, manual)?);
                }
                Err(error) => {
                    context.fail_route_diagnostics(index, Some(&error));
                    context.routes[index].state = InteractiveRouteState::Failed;
                    context.routes[index].error = Some(safe_interactive_error(
                        &error.with_auth_stage(crate::error::AuthStage::Submission),
                    ));
                }
            }
        }
        Ok(())
    }

    fn adopt_manual_captcha(
        &self,
        context: &mut InteractiveContext,
        index: usize,
        pending: PendingManualCaptcha,
    ) -> Result<CaptchaFrame> {
        if pending.username != context.login.username() {
            return Err(invalid_interaction());
        }
        let (challenge_id, now) = {
            let mut inner = self.interactive.lock_inner();
            inner.next_challenge += 1;
            (inner.next_challenge, self.interactive.now())
        };
        let handle = CaptchaChallenge::new(
            context.login.clone(),
            route_at(index),
            challenge_id,
            pending.created_at,
        );
        handle.ensure(&context.login, route_at(index), now)?;
        context.routes[index].state = InteractiveRouteState::CaptchaRequired;
        context.routes[index].automatic_attempted = true;
        context.routes[index].error = None;
        context.routes[index].pending = Some(PendingCaptcha {
            handle,
            page: pending.page,
        });
        Ok(pending.frame)
    }
}

async fn authenticate(
    runtime: &mut crate::runtime::ClientRuntime,
    auth: &mut crate::auth::AuthWorkflow,
    native: (&IbuaaCoordinator, &SharedAttempt),
    input: &DualLoginInput,
    stored: Option<&mut StoredRoute>,
    generation: u64,
) -> Result<
    Option<(
        Result<crate::domain::UserProfile>,
        Option<PendingManualCaptcha>,
    )>,
> {
    let Some(stored) = stored else {
        return Ok(None);
    };
    let attempt = stored
        .diagnostics
        .get_or_insert_with(|| runtime.begin_diagnostic_verification(generation));
    let result = attempt
        .scope(native.0.login(
            runtime,
            auth,
            LoginInput {
                username: input.username.trim().to_owned(),
                password: input.password.clone(),
            },
            true,
            Some(native.1),
        ))
        .await;
    Ok(Some((
        result.map_err(UbaaError::for_facade)?,
        auth.manual_captcha.take(),
    )))
}
