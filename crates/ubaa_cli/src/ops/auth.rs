mod cache;
mod interactive;
mod service;
pub(super) use interactive::terminal_required;

use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::{Binding, Session};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::{
    AccountScope, CampusPreference, DualLoginInput, LoginInput, LoginOutcome, LoginReadiness,
    RecoveryTarget, SecretValue, UbaaError, UserProfile,
};

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        auth.login, ["auth", "login"], "在本机登录，按当前网络准备认证路线，切号前确认清除旧资料", Auth, true, None, login;
        auth.status, ["auth", "status"], "查 UBAA 登录状态 logged_in 和双路线认证结果，与图形端独立", SchoolReadNoRetry, false, None, status;
        auth.logout, ["auth", "logout"], "退出账号，可同时清除本机数据", Auth, true, None, logout;
        auth.reauth_ibuaa, ["auth", "reauth-ibuaa"], "重新认证当前账号的 i 北航会话", Auth, true, None, reauth;
        user.show, ["user", "show"], "读取用户中心资料", SchoolRead, false, Some(RecoveryTarget::User), user;
        account.scope, ["account", "scope"], "查询当前账号的学段和校区", LocalRead, false, None, scope;
        account.set_campus, ["account", "set-campus"], "保存当前账号的校区偏好", LocalWrite, false, None, set_campus;
        cache.read, ["cache","read"], "离线查缓存，核对来源、时间和完整度", LocalRead, false, None, cache::read;
        cache.invalidate, ["cache","invalidate"], "按业务范围使本机缓存失效", LocalWrite, true, None, cache::invalidate;
        cache.usage, ["cache", "usage"], "读取业务缓存用量", LocalRead, false, None, usage;
        cache.clear, ["cache", "clear"], "清除业务缓存，可同时清理业务会话", LocalWrite, true, None, clear;
        app_service.status, ["app-service", "status"], "读取应用服务状态、公告和更新要求", LocalRead, false, None, service::status;
        app_service.mark_announcement_read, ["app-service", "mark-announcement-read"], "将公告标记为已读", LocalWrite, false, None, service::mark;
        app_service.dismiss_update, ["app-service", "dismiss-update"], "忽略指定版本的可选更新", LocalWrite, false, None, service::dismiss;
    );
}

pub(super) fn register_mcp(r: &mut OpRegistry) {
    define_op!(r;
        auth.login, ["auth","login"], "用本机已授权凭据恢复当前账号，或仅补验指定只读工具所需路线。需要人工处理时请在本机终端登录", Auth, true, None, mcp_login;
        auth.reauth_ibuaa, ["auth","reauth-ibuaa"], "用当前账号已授权的本机凭据重新认证 i 北航", Auth, true, None, mcp_reauth;
    );
}

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

#[derive(Default, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoginArgs {
    /// 统一认证账号。使用已保存凭据时须省略。
    #[serde(default)]
    username: String,
    /// 统一认证密码。优先使用终端隐藏输入或 --password-stdin。
    #[serde(default)]
    password: String,
    /// 使用当前账号在本机明确授权的已保存凭据，不可与账号或密码混用。
    #[serde(default)]
    use_saved: bool,
    /// 在系统安全存储中记住密码，允许同一配置的 CLI 和 MCP 自动登录。设为 false 在登录成功后删除。
    remember_password: Option<bool>,
    /// 已登录时仅补验指定只读操作需要的路线，例如 exam.terms。
    for_operation: Option<String>,
    /// 切换账号时允许清除原账号的本机数据。
    #[serde(default)]
    clear_previous: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct McpLogin {
    /// 仅补验指定只读工具需要的路线，例如 `ubaa_exam_terms`。不会执行原查询。
    for_operation: Option<String>,
}

async fn mcp_login(ctx: Context, input: McpLogin) -> Output<LoginOutcome> {
    // 现有会话可用时不消耗密码，也不重建账号或改变另一条路线。
    let target = interactive::recovery_target(input.for_operation.as_deref())?;
    if ctx.session().await?.can_restore() {
        let bound = ctx.bind_online(Binding::Read).await?;
        let ready = if let Some((_, target)) = target {
            Box::pin(bound.client.auth_status_for_read(target)).await?
        } else {
            let status = Box::pin(bound.client.auth_status()).await?;
            (status.readiness != LoginReadiness::NoneReady).then_some(status)
        };
        bound.session.transaction(|_, _| Ok(())).await?;
        if let Some(status) = ready {
            ctx.record_session(&bound.session);
            return Ok(OpSuccess::new(status));
        }
    }
    login(
        ctx,
        LoginArgs {
            use_saved: true,
            for_operation: input.for_operation,
            ..LoginArgs::default()
        },
    )
    .await
}

async fn saved_credentials(
    session: &Session,
    operation: Option<&str>,
) -> Result<DualLoginInput, OpError> {
    let Some(username) = session.username().filter(|_| session.can_restore()) else {
        return Err(interactive::terminal_required(None));
    };
    let password = session
        .saved_login()
        .await?
        .ok_or_else(|| interactive::terminal_required(operation))?;
    Ok(DualLoginInput {
        username: username.to_owned(),
        password: SecretValue::new(password.as_str()),
    })
}

async fn mcp_reauth(ctx: Context, _: Empty) -> Output<()> {
    let credentials = saved_credentials(&ctx.session().await?, None).await?;
    let bound = ctx.bind_online(Binding::Read).await?;
    let result = reauthenticate(&bound, credentials).await?;
    ctx.record_session(&bound.session);
    Ok(result)
}

async fn login(ctx: Context, input: LoginArgs) -> Output<LoginOutcome> {
    let target = interactive::recovery_target(input.for_operation.as_deref())?;
    if target.is_some() && (input.clear_previous || input.remember_password.is_some()) {
        return Err(OpError::invalid(
            "补验时不能切换账号或修改授权，请单独运行 auth login",
        ));
    }
    let mut session = ctx.session().await?;
    let credentials = if input.use_saved {
        if !input.password.is_empty() || !input.username.is_empty() {
            return Err(OpError::invalid("使用已保存凭据时不能同时传入账号或密码"));
        }
        saved_credentials(&session, target.map(|(id, _)| id)).await?
    } else {
        let username = input.username.trim();
        if username.is_empty() || input.password.is_empty() {
            return Err(OpError::invalid("用户名和密码不能为空"));
        }
        DualLoginInput {
            username: username.to_owned(),
            password: SecretValue::new(input.password),
        }
    };
    if target.is_some()
        && (!session.can_restore() || session.username() != Some(&credentials.username))
    {
        return Err(interactive::terminal_required(None));
    }
    let prompt = ctx.login_prompt.as_ref().and_then(|p| {
        p.lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
    });
    let request = interactive::LoginRequest {
        credentials,
        remember_password: input.remember_password,
        target,
        clear_previous: input.clear_previous,
    };
    let outcome = Box::pin(request.run(&ctx, &mut session, prompt)).await?;
    ctx.record_session(&session);
    Ok(OpSuccess::new(outcome))
}

#[derive(Serialize, JsonSchema)]
struct Status {
    logged_in: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    username: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    auth: Option<LoginOutcome>,
}
async fn status(ctx: Context, _: Empty) -> Output<Status> {
    let session = ctx.session().await?;
    if !session.can_restore() {
        return Ok(OpSuccess::new(Status {
            logged_in: false,
            username: None,
            auth: None,
        }));
    }
    let bound = ctx.bind_online(Binding::Read).await?;
    let auth = Box::pin(bound.client.auth_status()).await?;
    Ok(OpSuccess::new(Status {
        logged_in: auth.readiness != LoginReadiness::NoneReady,
        username: session.username().map(str::to_owned),
        auth: Some(auth),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Logout {
    /// 同时清除本机账号数据，默认保留。
    #[serde(default)]
    clear_data: bool,
}
async fn logout(ctx: Context, input: Logout) -> Output<()> {
    let mut session = ctx.session().await?;
    ctx.drop_bound().await;
    let logout = session.revoke().await?;
    let client = ctx.logout_client(&logout)?;
    let _lease = crate::session::ClientLease::new(client.clone());
    let cleanup = logout.prepare(&client).await;
    session.transaction(|_, _| Ok(())).await?;
    let result = Box::pin(client.logout_and_wait()).await;
    cleanup?;
    if input.clear_data && session.username().is_some() {
        session.clear_local().await?;
    }
    result?;
    Ok(OpSuccess::new(()))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Reauth {
    /// 当前已登录账号。
    username: String,
    /// 统一认证密码，勿记录或回显。
    password: String,
}
async fn reauth(ctx: Context, input: Reauth) -> Output<()> {
    let bound = ctx.bind_online(Binding::Read).await?;
    reauthenticate(
        &bound,
        DualLoginInput {
            username: input.username,
            password: SecretValue::new(input.password),
        },
    )
    .await
}

async fn reauthenticate(bound: &super::BoundClient, credentials: DualLoginInput) -> Output<()> {
    let result = Box::pin(bound.client.reauthenticate_ibuaa(LoginInput {
        username: credentials.username.clone(),
        password: credentials.password.clone(),
    }))
    .await;
    if let Err(error) = result {
        if error.is_captcha_required() {
            return Err(terminal_required(None));
        }
        return Err(rejection(&bound.session, &credentials, error).await);
    }
    Ok(OpSuccess::new(()))
}

async fn rejection(
    session: &crate::session::Session,
    credentials: &DualLoginInput,
    error: UbaaError,
) -> OpError {
    if error.code == ubaa_core::facade::ErrorCode::InvalidCredentials
        && let Err(storage) = session
            .clear_rejected_password(&credentials.username, &credentials.password)
            .await
    {
        return storage.into();
    }
    error.into()
}
async fn user(ctx: Context, _: Empty) -> Output<UserProfile> {
    ctx.run_routed_read(|client| async move { Box::pin(client.get_user_info()).await })
        .await
}

#[derive(Serialize, JsonSchema)]
#[serde(transparent)]
struct Scope(#[schemars(with = "ScopeSchema")] AccountScope);

#[derive(JsonSchema)]
#[serde(rename_all = "camelCase")]
#[allow(dead_code)]
struct ScopeSchema {
    academic: Option<String>,
    detected_campus: Option<String>,
    campus_preference: Campus,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SetCampus {
    /// 本机使用的校区偏好。
    #[schemars(with = "Campus")]
    campus: CampusPreference,
}
#[derive(JsonSchema)]
#[serde(rename_all = "lowercase")]
#[allow(dead_code)]
enum Campus {
    Auto,
    Beijing,
    Hangzhou,
}
async fn scope(ctx: Context, _: Empty) -> Output<Scope> {
    let bound = ctx.bind_online(Binding::Read).await?;
    Ok(OpSuccess::new(Scope(bound.client.account_scope())))
}
async fn set_campus(ctx: Context, input: SetCampus) -> Output<Scope> {
    let bound = ctx.bind_online(Binding::Read).await?;
    bound.session.user_db().await?.set_kv(
        ubaa_core::facade::SyncDomain::Preferences,
        "campus_preference",
        Some(serde_json::json!(input.campus).to_string()),
        chrono::Utc::now().timestamp_millis(),
    )?;
    Ok(OpSuccess::new(Scope(
        bound.client.set_campus_preference(input.campus),
    )))
}

#[derive(Serialize, JsonSchema)]
struct Usage {
    entry_count: u64,
    content_bytes: u64,
    database_bytes: u64,
    reusable_bytes: u64,
    soft_limit_bytes: u64,
    hard_limit_bytes: u64,
}
async fn usage(ctx: Context, _: Empty) -> Output<Usage> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let u = bound.client.cache_usage()?;
    Ok(OpSuccess::new(Usage {
        entry_count: u.entry_count,
        content_bytes: u.content_bytes,
        database_bytes: u.database_bytes,
        reusable_bytes: u.reusable_bytes,
        soft_limit_bytes: u.soft_limit_bytes,
        hard_limit_bytes: u.hard_limit_bytes,
    }))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Clear {
    /// 同时清理业务会话。
    #[serde(default)]
    include_business_session: bool,
}
async fn clear(ctx: Context, input: Clear) -> Output<()> {
    let bound = ctx.bind_online(Binding::Read).await?;
    bound.client.clear_cache()?;
    if input.include_business_session {
        bound.client.clear_business_session_cache();
    }
    Ok(OpSuccess::new(()))
}
