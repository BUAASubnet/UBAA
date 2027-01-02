//! 每次登录只存活于一次调用内。人工兜底只有交互终端可用。
use super::{Context, OpError};
use crate::{
    input::LoginPrompt,
    session::{Binding, Session},
};
use std::sync::Arc;
use ubaa_core::facade::{
    CaptchaAnswer, ConnectionMode, DualLoginInput, ErrorCode, InteractiveLoginHandle,
    InteractiveLoginOutcome as Attempt, InteractiveRouteState as State, LoginOutcome,
    RecoveryTarget, UbaaClient, UbaaError,
};

pub(in crate::ops) fn terminal_required(operation: Option<&str>) -> OpError {
    let suffix = operation.map_or_else(String::new, |id| format!(" --for-operation {id}"));
    UbaaError::authentication_required(format!(
        "请在使用相同配置的本机交互终端运行 ubaa-cli auth login{suffix}，完成后重新查询"
    ))
    .into()
}

pub(super) fn recovery_target(
    operation: Option<&str>,
) -> Result<Option<(&'static str, RecoveryTarget)>, OpError> {
    operation
        .map(|name| {
            crate::ops::find_by_id(name)
                .or_else(|| crate::ops::find_by_mcp_name(name))
                .filter(|spec| spec.kind.allows_read_recovery())
                .and_then(|spec| spec.recovery_target.map(|target| (spec.id, target)))
                .ok_or_else(|| OpError::invalid("请指定支持认证恢复的只读操作"))
        })
        .transpose()
}

fn ready(attempt: &Attempt) -> Option<ConnectionMode> {
    attempt
        .routes
        .iter()
        .find(|route| {
            route.state == State::Ready
                && attempt
                    .required_route
                    .is_none_or(|required| required == route.route)
        })
        .map(|r| r.route)
}

// 只要当前交互仍有效，提前返回或取消也要释放 Core 保存的挑战。
struct LoginScope<'a> {
    client: &'a UbaaClient,
    handle: InteractiveLoginHandle,
}
impl Drop for LoginScope<'_> {
    fn drop(&mut self) {
        if self.handle.is_active() {
            self.client.interactive_login_cancellation().cancel();
        }
        self.client.discard_cancelled_interactive_login();
    }
}

pub(super) struct LoginRequest {
    pub credentials: DualLoginInput,
    pub remember_password: Option<bool>,
    pub target: Option<(&'static str, RecoveryTarget)>,
    pub clear_previous: bool,
}

impl LoginRequest {
    pub async fn run(
        self,
        ctx: &Context,
        session: &mut Session,
        prompt: Option<LoginPrompt>,
    ) -> Result<LoginOutcome, OpError> {
        session.transaction(|_, _| Ok(())).await?;
        let (client, _lease) = if self.target.is_some() {
            let bound = ctx.bind_online(Binding::Read).await?;
            (bound.client, bound.lease)
        } else {
            let client = ctx.client()?;
            client.check_school_requests()?;
            client.begin_login_candidate()?;
            let lease = Arc::new(crate::session::ClientLease::new(client.clone()));
            (client, lease)
        };
        let login = LoginScope {
            client: &client,
            handle: client
                .interactive_login_cancellation()
                .begin(&self.credentials.username)?,
        };
        let handle = &login.handle;
        if let Some((_, target)) = self.target {
            Box::pin(client.prepare_quiet_recovery_for(handle, target)).await?;
        } else {
            Box::pin(client.prepare_quiet_login_for(handle)).await?;
        }
        let attempt = Box::pin(client.submit_quiet_login(handle, self.credentials.clone())).await?;
        let attempt = Box::pin(self.manual(&client, session, attempt, prompt)).await?;
        let Some(selected) = ready(&attempt) else {
            // 两路均失败时，不能让前一路的网络错误掩盖后一路明确的密码拒绝。
            let errors = attempt
                .routes
                .iter()
                .filter(|route| {
                    attempt
                        .required_route
                        .is_none_or(|required| required == route.route)
                })
                .filter_map(|route| route.error.as_ref());
            let error = errors
                .max_by_key(|error| error.code == ErrorCode::InvalidCredentials)
                .map_or_else(
                    || UbaaError::authentication_required("所需路线尚未登录"),
                    |e| UbaaError::new(e.code, e.kind, false, &e.message),
                );
            return Err(super::rejection(session, &self.credentials, error).await);
        };
        if self.target.is_some() {
            // 原地补验不登记账号、不改授权、不重放业务。
            session.transaction(|_, _| Ok(())).await?;
            let result =
                Box::pin(client.continue_interactive_login(handle, selected, false)).await?;
            session.transaction(|_, _| Ok(())).await?;
            Ok(result)
        } else {
            // 切号前关闭常驻客户端持有的旧账号数据库连接。
            ctx.drop_bound().await;
            Ok(Box::pin(session.finish_interactive(
                client.clone(),
                handle,
                selected,
                self.clear_previous,
                self.remember_password,
                self.credentials.password,
            ))
            .await?)
        }
    }

    async fn manual(
        &self,
        client: &UbaaClient,
        session: &Session,
        mut attempt: Attempt,
        mut prompt: Option<LoginPrompt>,
    ) -> Result<Attempt, OpError> {
        while ready(&attempt).is_none() {
            let Some(item) = attempt.routes.iter().find(|route| {
                matches!(route.state, State::CaptchaRequired | State::Prepared)
                    && attempt
                        .required_route
                        .is_none_or(|required| required == route.route)
            }) else {
                break;
            };
            let terminal = prompt
                .take()
                .ok_or_else(|| terminal_required(self.target.map(|(id, _)| id)))?;
            let answers = if item.state == State::Prepared {
                // 刷新已结束，必须等用户另行确认，不能因页面变为普通登录而自动 POST。
                prompt = Some(terminal.confirm_submit().await?);
                Vec::new()
            } else {
                let expired = || OpError::stale("验证码已失效，请重新登录");
                let frame = item.frame.as_ref().ok_or_else(expired)?;
                let challenge = item.challenge.clone().ok_or_else(expired)?;
                let (next, answer) = terminal.answer(item.route, frame).await?;
                prompt = Some(next);
                let Some(answer) = answer else {
                    session.transaction(|_, _| Ok(())).await?;
                    let mut refreshed =
                        Box::pin(client.refresh_interactive_captcha(&attempt.login, item.route))
                            .await?;
                    keep_unchanged_frames(&mut refreshed, attempt);
                    attempt = refreshed;
                    continue;
                };
                vec![CaptchaAnswer { challenge, answer }]
            };
            session.transaction(|_, _| Ok(())).await?;
            let mut next = Box::pin(client.submit_interactive_login(
                &attempt.login,
                self.credentials.clone(),
                answers,
            ))
            .await?;
            keep_unchanged_frames(&mut next, attempt);
            attempt = next;
        }
        Ok(attempt)
    }
}

fn keep_unchanged_frames(attempt: &mut Attempt, previous: Attempt) {
    // Core 只返回这次更新的帧。保留另一路仍有效且版本相同的图片。
    for (route, old) in attempt.routes.iter_mut().zip(previous.routes) {
        if route.frame.is_none()
            && route.route == old.route
            && route
                .challenge
                .as_ref()
                .zip(old.challenge.as_ref())
                .is_some_and(|(new, prev)| new.revision() == prev.revision())
        {
            route.frame = old.frame;
        }
    }
}
