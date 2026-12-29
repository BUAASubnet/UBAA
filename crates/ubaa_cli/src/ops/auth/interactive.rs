//! 登录挑战只在同一个服务进程内流转。任何 MCP 参数都不能开启本机授权。
use super::{Context, Empty, OpError, OpSuccess, Output, local};
use crate::session::{Binding, ClientLease, LoginConsent, Session};
use base64::{Engine, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::{Arc, Mutex};
use ubaa_core::facade::{
    CaptchaAnswer, CaptchaFrame, ConnectionMode, DualLoginInput, InteractiveLoginHandle,
    InteractiveLoginOutcome as Attempt, InteractiveRouteState as State, LoginOutcome,
    LoginReadiness, RecoveryTarget, SafeError, SecretValue, UbaaClient, UbaaError,
};
use uuid::Uuid;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Start {
    /// 强制走本地窗口，即使已授权对话展示。切换账号请在 CLI 本机执行。
    #[serde(default)]
    local: bool,
    /// 已登录时，仅补验指定只读工具需要的路线，例如 `ubaa_exam_terms`。不会执行该工具。
    for_operation: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct SessionId {
    /// 当前服务返回的交互标识。
    session_id: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Refresh {
    session_id: String,
    /// 只刷新当前待验证的路线。
    route: ConnectionMode,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CaptchaInput {
    route: ConnectionMode,
    /// 图片对应的版本，刷新后旧答案失效。
    revision: u64,
    /// 用户填写的验证码。
    answer: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Submit {
    session_id: String,
    /// 按待验证路线提交用户填写的答案。
    answers: Vec<CaptchaInput>,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Progress {
    /// 仅待验证时返回，在本次 MCP 连接内使用。
    session_id: Option<String>,
    readiness: LoginReadiness,
    routes: [RouteProgress; 2],
    required_route: Option<ConnectionMode>,
    registered: bool,
}
#[derive(Serialize, JsonSchema)]
struct RouteProgress {
    route: ConnectionMode,
    state: &'static str,
    revision: Option<u64>,
    valid_for_millis: u32,
    /// 返回的图片块中从 0 开始的序号，不计文本块。
    image_index: Option<usize>,
    error: Option<SafeError>,
}

pub(in crate::ops) struct Entry {
    client: Arc<UbaaClient>,
    handle: InteractiveLoginHandle,
    request: LoginRequest,
    pending: Mutex<Option<Attempt>>,
    cancelled: tokio::sync::Notify,
    pub(in crate::ops) revision: Option<u64>,
    _lease: Arc<ClientLease>,
}

impl Entry {
    pub(in crate::ops) fn cancel(&self) {
        self.cancelled.notify_one();
        if self.handle.is_active() {
            self.client.interactive_login_cancellation().cancel();
        }
        self.client.discard_cancelled_interactive_login();
    }
}
impl Drop for Entry {
    fn drop(&mut self) {
        self.cancel();
    }
}

fn expired() -> OpError {
    OpError::stale("交互登录或验证码已失效，请刷新或重新登录")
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

async fn failure(attempt: &Attempt, session: &Session, request: &LoginRequest) -> OpError {
    let error = attempt
        .routes
        .iter()
        .filter(|r| attempt.required_route.is_none_or(|mode| mode == r.route))
        .find_map(|r| r.error.as_ref())
        .map_or_else(
            || UbaaError::authentication_required("所需路线尚未登录"),
            |e| UbaaError::new(e.code, e.kind, false, &e.message),
        );
    super::rejection(session, &request.credentials, error).await
}

pub(super) fn recovery_target(operation: Option<&str>) -> Result<Option<RecoveryTarget>, OpError> {
    operation
        .map(|name| {
            crate::ops::find_by_id(name)
                .or_else(|| crate::ops::find_by_mcp_name(name))
                .and_then(|spec| spec.recovery_target)
                .ok_or_else(|| OpError::invalid("请指定支持认证恢复的只读操作"))
        })
        .transpose()
}

pub(super) struct LoginRequest {
    pub credentials: DualLoginInput,
    pub consent: LoginConsent,
    pub target: Option<RecoveryTarget>,
    pub clear_previous: bool,
}

impl LoginRequest {
    async fn begin(
        &self,
        ctx: &Context,
        session: &Session,
    ) -> Result<(Arc<UbaaClient>, Arc<ClientLease>, Attempt), OpError> {
        // 等待窗口或终端确认期间，另一进程可能已退出或换号。
        session.transaction(|_, _| Ok(())).await?;
        let (client, lease) = if self.target.is_some() {
            if session.username() != Some(&self.credentials.username) || !session.can_restore() {
                return Err(
                    UbaaError::authentication_required("请先登录当前账号，再补验所需路线").into(),
                );
            }
            let bound = ctx.bind_online(Binding::Read).await?;
            (bound.client, bound.lease)
        } else {
            let client = ctx.client()?;
            client.check_school_requests()?;
            client.begin_login_candidate()?;
            let lease = Arc::new(session.listen(client.clone(), false));
            (client, lease)
        };
        let handle = client
            .interactive_login_cancellation()
            .begin(&self.credentials.username)?;
        if let Some(target) = self.target {
            Box::pin(client.prepare_quiet_recovery_for(&handle, target)).await?;
        } else {
            Box::pin(client.prepare_quiet_login_for(&handle)).await?;
        }
        let attempt =
            Box::pin(client.submit_quiet_login(&handle, self.credentials.clone())).await?;
        Ok((client, lease, attempt))
    }

    async fn complete(
        &self,
        client: &UbaaClient,
        session: &mut Session,
        handle: &InteractiveLoginHandle,
        selected: ConnectionMode,
    ) -> Result<LoginOutcome, OpError> {
        if self.target.is_some() {
            // 同号原地补验不重新登记账号，不改凭据授权，不清除另一条路线。
            session.transaction(|_, _| Ok(())).await?;
            let result =
                Box::pin(client.continue_interactive_login(handle, selected, false)).await?;
            session.transaction(|_, _| Ok(())).await?;
            Ok(result)
        } else {
            Ok(Box::pin(session.finish_interactive(
                client,
                handle,
                selected,
                self.clear_previous,
                self.consent,
                self.credentials.password.clone(),
            ))
            .await?)
        }
    }
}

fn pending(attempt: &Attempt) -> bool {
    attempt.routes.iter().any(|r| {
        r.state == State::CaptchaRequired
            && attempt.required_route.is_none_or(|route| r.route == route)
    })
}

pub(super) fn png(frame: &CaptchaFrame) -> Result<String, OpError> {
    Ok(STANDARD.encode(crate::input::captcha_png(frame)?))
}

pub(super) async fn start(ctx: Context, input: Start) -> Output<Progress> {
    let session = ctx.session().await?;
    let target = recovery_target(input.for_operation.as_deref())?;
    ctx.interactive().clear();
    if target.is_some() && !session.can_restore() {
        return Err(UbaaError::authentication_required("请先登录，再补验所需路线").into());
    }
    let mut window = local::Window::default();
    let (credentials, consent) = window
        .credentials(&session, input.local, target.is_some())
        .await?;
    let request = LoginRequest {
        credentials,
        consent,
        target,
        clear_previous: false,
    };
    let (client, lease, attempt) = Box::pin(request.begin(&ctx, &session)).await?;
    let entry = Arc::new(Entry {
        client,
        request,
        handle: attempt.login.clone(),
        pending: Mutex::default(),
        cancelled: tokio::sync::Notify::new(),
        revision: session.revision(),
        _lease: lease,
    });
    let id = Uuid::new_v4().to_string();
    let window = (input.local || !consent.captcha_in_chat).then_some(window);
    let result = Box::pin(advance(&ctx, &id, &entry, attempt, window)).await?;
    if !result.data.registered {
        ctx.hold_login(id, entry);
    }
    Ok(result)
}

pub(super) async fn reauth(ctx: Context, _: Empty) -> Output<()> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let (credentials, _) = local::Window::default()
        .credentials(&bound.session, false, true)
        .await?;
    bound.session.transaction(|_, _| Ok(())).await?;
    super::reauthenticate(&bound, credentials).await
}

fn lookup(ctx: &Context, id: &str) -> Result<Arc<Entry>, OpError> {
    ctx.interactive()
        .get(id)
        .cloned()
        .filter(|e| e.handle.is_active())
        .ok_or_else(expired)
}

pub(super) async fn cancel(ctx: Context, input: SessionId) -> Output<()> {
    let entry = ctx
        .interactive()
        .remove(&input.session_id)
        .ok_or_else(expired)?;
    entry.cancel();
    Ok(OpSuccess::new(()))
}

pub(super) async fn finish(ctx: Context, input: SessionId) -> Output<Progress> {
    let entry = lookup(&ctx, &input.session_id)?;
    let attempt = entry
        .pending
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .take()
        .ok_or_else(expired)?;
    let result = tokio::select! {
        biased;
        ()=entry.cancelled.notified()=> Err(expired()),
        result=Box::pin(advance(&ctx, &input.session_id, &entry, attempt, Some(local::Window::default())))=>result,
    };
    ctx.interactive().remove(&input.session_id);
    result
}

pub(super) async fn refresh(ctx: Context, input: Refresh) -> Output<Progress> {
    let entry = lookup(&ctx, &input.session_id)?;
    {
        let guard = entry
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let attempt = guard.as_ref().ok_or_else(expired)?;
        if !attempt
            .routes
            .iter()
            .any(|r| r.route == input.route && r.state == State::CaptchaRequired)
        {
            return Err(expired());
        }
    }
    let next = Box::pin(refresh_route(
        &entry.client,
        &entry.request.credentials,
        &entry.handle,
        input.route,
    ))
    .await?;
    Box::pin(advance(&ctx, &input.session_id, &entry, next, None)).await
}

pub(super) async fn submit(ctx: Context, input: Submit) -> Output<Progress> {
    let entry = lookup(&ctx, &input.session_id)?;
    if input.answers.is_empty()
        || input.answers.len() > 2
        || (input.answers.len() == 2 && input.answers[0].route == input.answers[1].route)
    {
        return Err(OpError::invalid("请按路线填写验证码"));
    }
    let answers = {
        let guard = entry
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let attempt = guard.as_ref().ok_or_else(expired)?;
        let mut answers = Vec::new();
        for item in input.answers {
            let route = attempt
                .routes
                .iter()
                .find(|r| r.route == item.route)
                .ok_or_else(expired)?;
            let challenge = route
                .challenge
                .as_ref()
                .filter(|c| c.revision() == item.revision)
                .ok_or_else(expired)?;
            if item.answer.trim().is_empty() || item.answer.len() > 1024 {
                return Err(OpError::invalid("验证码为空或过长"));
            }
            answers.push(CaptchaAnswer {
                challenge: challenge.clone(),
                answer: SecretValue::new(item.answer.trim()),
            });
        }
        answers
    };
    let next = Box::pin(entry.client.submit_interactive_login(
        &entry.handle,
        entry.request.credentials.clone(),
        answers,
    ))
    .await
    .map_err(|e| {
        if e.code == ubaa_core::facade::ErrorCode::InvalidInput {
            expired()
        } else {
            e.into()
        }
    })?;
    Box::pin(advance(&ctx, &input.session_id, &entry, next, None)).await
}

async fn refresh_route(
    client: &UbaaClient,
    credentials: &DualLoginInput,
    handle: &InteractiveLoginHandle,
    route: ConnectionMode,
) -> Result<Attempt, OpError> {
    let mut next = Box::pin(client.refresh_interactive_captcha(handle, route)).await?;
    if next.routes.iter().any(|r| r.state == State::Prepared) {
        next = Box::pin(client.submit_interactive_login(handle, credentials.clone(), Vec::new()))
            .await?;
    }
    Ok(next)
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

async fn advance(
    ctx: &Context,
    id: &str,
    entry: &Entry,
    mut attempt: Attempt,
    window: Option<local::Window>,
) -> Output<Progress> {
    let mut session = ctx.session().await?;
    let previous = entry
        .pending
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .take();
    if let Some(previous) = previous {
        keep_unchanged_frames(&mut attempt, previous);
    }
    let in_chat = window.is_none() && entry.request.consent.captcha_in_chat;
    if !in_chat {
        attempt = Box::pin(manual(
            &entry.client,
            &session,
            &entry.request.credentials,
            attempt,
            None,
            window,
        ))
        .await?;
    }
    if !entry.handle.is_active() {
        return Err(expired());
    }
    let selected = ready(&attempt);
    let registered = selected.is_some();
    if let Some(route) = selected {
        ctx.interactive().remove(id);
        Box::pin(
            entry
                .request
                .complete(&entry.client, &mut session, &entry.handle, route),
        )
        .await?;
        ctx.record_session(&session);
    } else {
        if !pending(&attempt) {
            ctx.interactive().remove(id);
            return Err(failure(&attempt, &session, &entry.request).await);
        }
        session.transaction(|_, _| Ok(())).await?;
    }
    let mut images = Vec::new();
    let mut routes = Vec::with_capacity(2);
    for r in &attempt.routes {
        let image_index = if !registered
            && in_chat
            && let Some(frame) = r.frame.as_ref()
        {
            images.push(png(frame)?);
            Some(images.len() - 1)
        } else {
            None
        };
        routes.push(RouteProgress {
            route: r.route,
            state: match r.state {
                State::Ready => "ready",
                State::Failed => "failed",
                State::Prepared => "prepared",
                State::CaptchaRequired if registered => "not_ready",
                State::CaptchaRequired => "captcha_required",
            },
            revision: r
                .challenge
                .as_ref()
                .filter(|_| !registered)
                .map(ubaa_core::facade::CaptchaChallenge::revision),
            valid_for_millis: if registered { 0 } else { r.valid_for_millis },
            image_index,
            error: r.error.clone(),
        });
    }
    let result = Progress {
        session_id: (!registered).then(|| id.to_owned()),
        readiness: attempt.readiness,
        required_route: attempt.required_route,
        registered,
        routes: routes
            .try_into()
            .map_err(|_| OpError::internal("路线数量异常"))?,
    };
    if !registered {
        if let Some(output) = &ctx.captcha_images {
            let _ = output.set(images);
        }
        *entry
            .pending
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(attempt);
    }
    Ok(OpSuccess::new(result))
}

async fn manual(
    client: &UbaaClient,
    session: &Session,
    credentials: &DualLoginInput,
    mut attempt: Attempt,
    mut prompt: Option<crate::input::LoginPrompt>,
    mut window: Option<local::Window>,
) -> Result<Attempt, OpError> {
    while ready(&attempt).is_none() && pending(&attempt) {
        let item = attempt
            .routes
            .iter()
            .find(|route| {
                route.state == State::CaptchaRequired
                    && route.frame.is_some()
                    && attempt.required_route.is_none_or(|r| r == route.route)
            })
            .ok_or_else(expired)?;
        let frame = item.frame.as_ref().ok_or_else(expired)?;
        let challenge = item.challenge.clone().ok_or_else(expired)?;
        let answer = if let Some(window) = &mut window {
            window
                .answer(item.route, frame, item.error.is_some())
                .await?
        } else if let Some(terminal) = prompt.take() {
            let (next, answer) = terminal.answer(item.route, frame).await?;
            prompt = Some(next);
            answer
        } else {
            return Err(UbaaError::authentication_required(
                "需要验证码，请在交互终端运行 ubaa-cli auth login，或在桌面加 --window",
            )
            .into());
        };
        session.transaction(|_, _| Ok(())).await?;
        let mut next = if let Some(answer) = answer {
            let answers = vec![CaptchaAnswer { challenge, answer }];
            Box::pin(client.submit_interactive_login(&attempt.login, credentials.clone(), answers))
                .await?
        } else {
            Box::pin(refresh_route(
                client,
                credentials,
                &attempt.login,
                item.route,
            ))
            .await?
        };
        keep_unchanged_frames(&mut next, attempt);
        attempt = next;
    }
    Ok(attempt)
}

pub(super) async fn terminal(
    ctx: &Context,
    session: &mut Session,
    request: LoginRequest,
    prompt: Option<crate::input::LoginPrompt>,
    window: Option<local::Window>,
) -> Result<LoginOutcome, OpError> {
    let (client, _lease, attempt) = Box::pin(request.begin(ctx, session)).await?;
    let attempt = Box::pin(manual(
        &client,
        session,
        &request.credentials,
        attempt,
        prompt,
        window,
    ))
    .await?;
    let Some(selected) = ready(&attempt) else {
        return Err(failure(&attempt, session, &request).await);
    };
    Box::pin(request.complete(&client, session, &attempt.login, selected)).await
}
