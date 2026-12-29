mod cache;
mod interactive;
mod service;

use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::{Binding, Credential, LoginOptions};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::{
    AccountScope, CampusPreference, DualLoginInput, LoginInput, LoginOutcome, LoginReadiness,
    RecoveryTarget, SecretValue, UbaaError, UserProfile,
};

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        auth.login, ["auth", "login"], "登录共享账号。切号须显式确认清除原账号的本机数据", Auth, true, None, login;
        auth.status, ["auth", "status"], "查询当前登录状态和双路线认证结果", SchoolReadNoRetry, false, None, status;
        auth.logout, ["auth", "logout"], "退出共享账号。只有明确确认后才清除全部本机账号数据", Auth, true, None, logout;
        auth.reauth_ibuaa, ["auth", "reauth-ibuaa"], "重新认证当前账号的 i 北航会话", Auth, true, None, reauth;
        auth.interactive.prepare, ["auth", "interactive", "prepare"], "准备交互登录，返回会话标识和两条路线的验证码", Auth, false, None, interactive::prepare;
        auth.interactive.refresh_captcha, ["auth", "interactive", "refresh-captcha"], "刷新指定路线验证码", Auth, false, None, interactive::refresh;
        auth.interactive.submit, ["auth", "interactive", "submit"], "提交密码和验证码，双路线就绪时自动登记账号", Auth, true, None, interactive::submit;
        auth.interactive.continue, ["auth", "interactive", "continue"], "选择已就绪路线完成交互登录并登记账号", Auth, true, None, interactive::finish;
        auth.interactive.cancel, ["auth", "interactive", "cancel"], "取消并丢弃交互登录", Auth, true, None, interactive::cancel;
        user.show, ["user", "show"], "读取用户中心资料", SchoolRead, false, Some(RecoveryTarget::User), user;
        account.scope, ["account", "scope"], "查询当前账号的学段和校区", LocalRead, false, None, scope;
        account.set_campus, ["account", "set-campus"], "保存当前账号的校区偏好", LocalWrite, false, None, set_campus;
        cache.read, ["cache","read"], "按精确查询离线读取最近缓存及其来源", LocalRead, false, None, cache::read;
        cache.invalidate, ["cache","invalidate"], "按业务范围使本机缓存失效", LocalWrite, true, None, cache::invalidate;
        cache.usage, ["cache", "usage"], "读取业务缓存用量", LocalRead, false, None, usage;
        cache.clear, ["cache", "clear"], "清除业务缓存，可同时清理业务会话", LocalWrite, true, None, clear;
        app_service.status, ["app-service", "status"], "读取应用服务状态、公告和更新要求", LocalRead, false, None, service::status;
        app_service.mark_announcement_read, ["app-service", "mark-announcement-read"], "将公告标记为已读", LocalWrite, false, None, service::mark;
        app_service.dismiss_update, ["app-service", "dismiss-update"], "忽略指定版本的可选更新", LocalWrite, false, None, service::dismiss;
    );
}

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoginArgs {
    username: String,
    password: String,
    /// 在共享系统安全存储中记住密码，默认只登记会话。
    #[serde(default)]
    remember_password: bool,
    /// 允许凭据用于会话失效后的自动登录，须同时选择记住密码。
    #[serde(default)]
    auto_login: bool,
    /// 确认切换账号并清除原账号在 UI、CLI 和 MCP 共用的全部本机数据，默认关闭。
    #[serde(default)]
    clear_previous: bool,
}
fn login_credential(
    username: &str,
    password: &str,
    remember: bool,
    auto_login: bool,
) -> Result<Option<Credential>, OpError> {
    if auto_login && !remember {
        return Err(OpError::invalid(
            "自动登录须同时指定 --remember-password（remember_password=true）",
        ));
    }
    Ok(remember.then(|| Credential {
        username: username.to_owned(),
        password: zeroize::Zeroizing::new(password.to_owned()),
        auto_login,
    }))
}

async fn login(ctx: Context, input: LoginArgs) -> Output<LoginOutcome> {
    if input.username.trim().is_empty() || input.password.is_empty() {
        return Err(OpError::invalid("用户名和密码不能为空"));
    }
    let mut session = ctx.session().await?;
    let client = ctx.client()?;
    let _lease = session.listen(client.clone(), false);
    client.check_school_requests()?;
    client.begin_login_candidate()?;
    let options = LoginOptions {
        clear_previous: input.clear_previous,
        credential: login_credential(
            &input.username,
            &input.password,
            input.remember_password,
            input.auto_login,
        )?,
    };
    let credentials = DualLoginInput {
        username: input.username,
        password: SecretValue::new(input.password),
    };
    if let Some(prompt) = &ctx.login_prompt {
        let prompt = prompt
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
            .ok_or_else(|| OpError::internal("登录输入已使用"))?;
        let outcome = Box::pin(interactive::terminal(
            &client,
            &mut session,
            credentials,
            options,
            prompt,
        ))
        .await?;
        ctx.record_session(&session);
        return Ok(OpSuccess::new(outcome));
    }
    let outcome = Box::pin(client.login(credentials)).await?;
    if outcome.readiness == LoginReadiness::NoneReady {
        let error = outcome
            .routes
            .iter()
            .find_map(|route| route.error.as_ref())
            .map_or_else(
                || UbaaError::authentication_required("两条路线均未登录"),
                |e| UbaaError::new(e.code, e.kind, false, &e.message),
            );
        return Ok(OpSuccess {
            partial_error: Some(error.into()),
            ..OpSuccess::new(outcome)
        });
    }
    session.register(client, options).await?;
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
    /// 一并清除当前共享账号的全部本机数据，需要同时确认。
    #[serde(default)]
    clear_data: bool,
    /// 确认永久删除共享的日程、缓存、助手数据、偏好及凭据。
    #[serde(default)]
    confirm_clear: bool,
}
async fn logout(ctx: Context, input: Logout) -> Output<()> {
    if input.clear_data != input.confirm_clear {
        return Err(OpError::invalid(
            "清除共享账号数据必须同时指定 --clear-data 和 --confirm-clear，普通退出请省略两项",
        ));
    }
    let mut session = ctx.session().await?;
    let logout = session.revoke().await?;
    ctx.interactive().clear();
    let client = ctx.client()?;
    let _lease = session.listen(client.clone(), false);
    let cleanup = logout.prepare(&client).await;
    session.check_current().await?;
    let result = Box::pin(client.logout_and_wait()).await;
    // 失活仍会保留 SQLite 连接。Windows 删除数据库前必须先释放本次清理的句柄。
    client.unbind_repository();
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
    username: String,
    password: String,
}
async fn reauth(ctx: Context, input: Reauth) -> Output<()> {
    let bound = ctx.bind_online(Binding::Read).await?;
    Box::pin(bound.client.reauthenticate_ibuaa(LoginInput {
        username: input.username,
        password: SecretValue::new(input.password),
    }))
    .await?;
    Ok(OpSuccess::new(()))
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
    bound.session.save_campus(input.campus).await?;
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
    #[serde(default)]
    include_business_session: bool,
    #[serde(flatten)]
    confirmation: super::ConfirmClear,
}
async fn clear(ctx: Context, input: Clear) -> Output<()> {
    input.confirmation.require()?;
    let bound = ctx.bind_online(Binding::Read).await?;
    bound.client.clear_cache()?;
    if input.include_business_session {
        bound.client.clear_business_session_cache();
    }
    Ok(OpSuccess::new(()))
}
