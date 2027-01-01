use super::{Context, OpError, OpSuccess, Output, default_clear};
use crate::ops::context::InteractiveLoginEntry as Entry;
use base64::{Engine, engine::general_purpose::STANDARD};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::{
    CaptchaAnswer, ConnectionMode, DualLoginInput, InteractiveLoginOutcome, InteractiveRouteState,
    LoginOutcome, LoginReadiness, SafeError, SecretValue, UserProfile,
};
use uuid::Uuid;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Prepare {
    /// 统一认证账号。
    username: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Refresh {
    /// 取本次交互登录的 `session_id`。
    session_id: String,
    /// 需要刷新验证码的路线。
    route: ConnectionMode,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct CaptchaInput {
    /// 验证码所属路线。
    route: ConnectionMode,
    /// 取该路线最新的 `revision`。
    revision: u64,
    /// 该版本图片的验证码答案。
    answer: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Submit {
    /// 取本次交互登录的 `session_id`。
    session_id: String,
    /// 统一认证密码，勿记录或回显。
    password: String,
    /// 按需要验证码的路线分别填写。
    #[serde(default)]
    answers: Vec<CaptchaInput>,
    /// 切换账号时清除原账号本机数据，默认开启。
    #[serde(default = "default_clear")]
    clear_previous: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Continue {
    /// 取本次交互登录的 `session_id`。
    session_id: String,
    /// 选择已就绪的认证路线。
    route: ConnectionMode,
    /// 固定使用所选就绪路线。
    #[serde(default)]
    pin_ready_route: bool,
    /// 切换账号时清除原账号本机数据，默认开启。
    #[serde(default = "default_clear")]
    clear_previous: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Cancel {
    /// 取本次交互登录的 `session_id`。
    session_id: String,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Progress {
    session_id: String,
    readiness: LoginReadiness,
    routes: [RouteProgress; 2],
    required_route: Option<ConnectionMode>,
    profile: Option<UserProfile>,
    registered: bool,
}
#[derive(Serialize, JsonSchema)]
struct RouteProgress {
    route: ConnectionMode,
    state: &'static str,
    revision: Option<u64>,
    valid_for_millis: u32,
    image: Option<Image>,
    error: Option<SafeError>,
}
#[derive(Serialize, JsonSchema)]
struct Image {
    width: u32,
    height: u32,
    /// 从左上角起逐行排列，每个像素按 RGBA 顺序占四字节。
    rgba_base64: String,
}

fn progress(
    id: String,
    entry: &Entry,
    outcome: InteractiveLoginOutcome,
    registered: bool,
) -> Output<Progress> {
    if !registered && !entry.handle.is_active() {
        return Err(expired());
    }
    let mut challenges = entry
        .challenges
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    challenges.clear();
    let routes = outcome.routes.map(|r| {
        let revision = r.challenge.map(|challenge| {
            let revision = challenge.revision();
            challenges.insert(r.route, challenge);
            revision
        });
        RouteProgress {
            route: r.route,
            state: match r.state {
                InteractiveRouteState::Prepared => "prepared",
                InteractiveRouteState::CaptchaRequired => "captcha_required",
                InteractiveRouteState::Ready => "ready",
                InteractiveRouteState::Failed => "failed",
            },
            revision,
            valid_for_millis: r.valid_for_millis,
            image: r.frame.map(|f| Image {
                width: f.width,
                height: f.height,
                rgba_base64: STANDARD.encode(f.rgba),
            }),
            error: r.error,
        }
    });
    Ok(OpSuccess::new(Progress {
        session_id: id,
        routes,
        readiness: outcome.readiness,
        required_route: outcome.required_route,
        profile: outcome.profile,
        registered,
    }))
}

fn expired() -> OpError {
    OpError::stale("交互登录或验证码已失效，请重新准备")
}
fn lookup(ctx: &Context, id: &str) -> Result<Arc<Entry>, OpError> {
    ctx.interactive().get(id).cloned().ok_or_else(expired)
}

pub(super) async fn prepare(ctx: Context, input: Prepare) -> Output<Progress> {
    let session = ctx.session().await?;
    let client = ctx.client()?;
    client.check_school_requests()?;
    client.begin_login_candidate()?;
    let cancellation = client.interactive_login_cancellation();
    let handle = cancellation.begin(&input.username)?;
    let entry = Arc::new(Entry {
        _lease: crate::session::ClientLease::new(&client),
        client,
        handle,
        cancellation,
        username: input.username,
        challenges: std::sync::Mutex::default(),
        revision: session.revision(),
    });
    let outcome = Box::pin(entry.client.prepare_interactive_login_for(&entry.handle)).await?;
    let id = Uuid::new_v4().to_string();
    let result = progress(id.clone(), &entry, outcome, false)?;
    ctx.interactive().insert(id, entry);
    Ok(result)
}

pub(super) async fn refresh(ctx: Context, input: Refresh) -> Output<Progress> {
    let entry = lookup(&ctx, &input.session_id)?;
    let outcome = Box::pin(
        entry
            .client
            .refresh_interactive_captcha(&entry.handle, input.route),
    )
    .await?;
    progress(input.session_id, &entry, outcome, false)
}

pub(super) async fn submit(ctx: Context, input: Submit) -> Output<Progress> {
    let entry = lookup(&ctx, &input.session_id)?;
    let answers = {
        let challenges = entry
            .challenges
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        input
            .answers
            .into_iter()
            .map(|answer| {
                let challenge = challenges
                    .get(&answer.route)
                    .filter(|c| c.revision() == answer.revision)
                    .cloned()
                    .ok_or_else(expired)?;
                Ok(CaptchaAnswer {
                    challenge,
                    answer: SecretValue::new(answer.answer),
                })
            })
            .collect::<Result<Vec<_>, OpError>>()?
    };
    let credentials = DualLoginInput {
        username: entry.username.clone(),
        password: SecretValue::new(input.password),
    };
    let outcome = Box::pin(entry.client.submit_interactive_login(
        &entry.handle,
        credentials,
        answers,
    ))
    .await?;
    let ready = outcome.readiness == LoginReadiness::AllReady;
    if ready {
        complete(
            &ctx,
            &input.session_id,
            &entry,
            ConnectionMode::Direct,
            false,
            input.clear_previous,
        )
        .await?;
    }
    progress(input.session_id, &entry, outcome, ready)
}

async fn complete(
    ctx: &Context,
    id: &str,
    entry: &Entry,
    route: ConnectionMode,
    pin: bool,
    clear: bool,
) -> Result<LoginOutcome, OpError> {
    let mut session = ctx.session().await?;
    ctx.drop_bound().await;
    let result =
        Box::pin(session.finish_interactive(&entry.client, &entry.handle, route, pin, clear)).await;
    if result.is_ok() {
        ctx.record_session(&session);
    }
    if result.is_ok() || !entry.handle.is_active() {
        ctx.interactive().remove(id);
    }
    Ok(result?)
}

pub(super) async fn finish(ctx: Context, input: Continue) -> Output<LoginOutcome> {
    let entry = lookup(&ctx, &input.session_id)?;
    let result = complete(
        &ctx,
        &input.session_id,
        &entry,
        input.route,
        input.pin_ready_route,
        input.clear_previous,
    )
    .await?;
    Ok(OpSuccess::new(result))
}
pub(super) async fn cancel(ctx: Context, input: Cancel) -> Output<()> {
    let entry = ctx
        .interactive()
        .remove(&input.session_id)
        .ok_or_else(expired)?;
    entry.cancellation.cancel();
    entry.client.discard_cancelled_interactive_login();
    Ok(OpSuccess::new(()))
}

// 一次性命令直接持有 Core 句柄，验证码和答案不经过 JSON 输出。
pub(super) async fn terminal(
    ctx: &Context,
    client: &Arc<ubaa_core::facade::UbaaClient>,
    session: &mut crate::session::Session,
    credentials: DualLoginInput,
    clear: bool,
    mut prompt: crate::input::LoginPrompt,
) -> Result<LoginOutcome, OpError> {
    use ubaa_core::facade::UbaaError;
    let handle = client
        .interactive_login_cancellation()
        .begin(&credentials.username)?;
    let mut outcome = Box::pin(client.prepare_interactive_login_for(&handle)).await?;
    loop {
        let mut answers = Vec::new();
        for route in &outcome.routes {
            if let (Some(challenge), Some(frame)) = (&route.challenge, &route.frame) {
                let answer;
                (prompt, answer) = prompt.answer(route.route, frame).await?;
                answers.push(CaptchaAnswer {
                    challenge: challenge.clone(),
                    answer,
                });
            }
        }
        if answers.is_empty()
            && !outcome
                .routes
                .iter()
                .any(|r| r.state == InteractiveRouteState::Prepared)
        {
            if let Some(ready) = outcome
                .routes
                .iter()
                .find(|r| r.state == InteractiveRouteState::Ready)
            {
                ctx.drop_bound().await;
                return Ok(Box::pin(session.finish_interactive(
                    client,
                    &handle,
                    ready.route,
                    false,
                    clear,
                ))
                .await?);
            }
            let error = outcome
                .routes
                .iter()
                .find_map(|r| r.error.as_ref())
                .map_or_else(
                    || UbaaError::authentication_required("两条路线均未登录"),
                    |e| UbaaError::new(e.code, e.kind, false, &e.message),
                );
            return Err(error.into());
        }
        outcome = Box::pin(client.submit_interactive_login(&handle, credentials.clone(), answers))
            .await?;
    }
}
