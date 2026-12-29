mod cache;
mod interactive;
mod local;
pub(super) use interactive::Entry as InteractiveLoginEntry;
mod service;

use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::{Binding, LoginConsent};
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
        auth.login, ["auth","login"], "在本机发起登录。勿索要密码。检查 registered，按需展示验证码图片", Auth, true, None, interactive::start;
        auth.reauth_ibuaa, ["auth","reauth-ibuaa"], "用当前账号的本地授权重新认证 i 北航，必要时在本机输入", Auth, true, None, interactive::reauth;
        auth.interactive.prepare, [], "开始同进程登录，替换未完成的交互。若已 registered 无需提交", Auth, true, None, interactive::start;
        auth.interactive.refresh_captcha, [], "刷新待验证路线的图片，使用新 revision", Auth, false, None, interactive::refresh;
        auth.interactive.submit, [], "提交用户填写的验证码，检查 registered，勿传密码", Auth, true, None, interactive::submit;
        auth.interactive.continue, [], "切换到本地窗口继续未完成的验证", Auth, true, None, interactive::finish;
        auth.interactive.cancel, [], "取消并释放本次登录", Auth, true, None, interactive::cancel;
    );
}

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct LoginArgs {
    /// 统一认证账号。使用已保存凭据时可以省略。
    #[serde(default)]
    username: String,
    /// 统一认证密码。优先使用终端隐藏输入或 --password-stdin。
    #[serde(default)]
    password: String,
    /// 使用本机已保存凭据。未允许自动登录时须在终端确认。
    #[serde(default)]
    use_saved: bool,
    /// 在本机系统安全存储中记住密码。
    remember_password: Option<bool>,
    /// 允许同账号自动登录。启用时同时记住密码。
    auto_login: Option<bool>,
    /// 允许当前账号的验证码通过 MCP 图片发送到对话。
    captcha_in_chat: Option<bool>,
    /// 在 Flutter 窗口中登录。已传入账号和密码时仅在需要验证码时弹窗。
    #[serde(default)]
    window: bool,
    /// 已登录时仅补验指定只读操作需要的路线，例如 exam.terms。
    for_operation: Option<String>,
    /// 切换账号时允许清除原账号的本机数据。
    #[serde(default)]
    clear_previous: bool,
}
async fn login(ctx: Context, input: LoginArgs) -> Output<LoginOutcome> {
    let mut session = ctx.session().await?;
    let mut prompt = ctx.login_prompt.as_ref().and_then(|p| {
        p.lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
    });
    let target = interactive::recovery_target(input.for_operation.as_deref())?;
    if target.is_some()
        && (input.clear_previous
            || input.remember_password.is_some()
            || input.auto_login.is_some()
            || input.captcha_in_chat.is_some())
    {
        return Err(OpError::invalid(
            "补验时不能切换账号或修改授权，请单独运行 auth login",
        ));
    }
    if target.is_some() && !session.can_restore() {
        return Err(UbaaError::authentication_required("请先登录，再补验所需路线").into());
    }
    let clear_previous = input.clear_previous;
    let mut window = input.window.then(local::Window::default);
    let (credentials, consent) = if let Some(dialog) = &mut window
        && !input.use_saved
        && input.username.is_empty()
        && input.password.is_empty()
    {
        if clear_previous
            || input.remember_password.is_some()
            || input.auto_login.is_some()
            || input.captcha_in_chat.is_some()
        {
            return Err(OpError::invalid(
                "窗口登录请在窗口内选择授权，切换账号请在终端确认",
            ));
        }
        dialog.credentials(&session, true, target.is_some()).await?
    } else {
        input.credentials(&session, &mut prompt).await?
    };
    let request = interactive::LoginRequest {
        credentials,
        consent,
        target,
        clear_previous,
    };
    let outcome = Box::pin(interactive::terminal(
        &ctx,
        &mut session,
        request,
        prompt,
        window,
    ))
    .await?;
    ctx.record_session(&session);
    Ok(OpSuccess::new(outcome))
}

impl LoginArgs {
    async fn credentials(
        self,
        session: &crate::session::Session,
        prompt: &mut Option<crate::input::LoginPrompt>,
    ) -> Result<(DualLoginInput, LoginConsent), OpError> {
        let (username, password, saved) = if self.use_saved {
            if !self.password.is_empty() {
                return Err(OpError::invalid("使用已保存凭据时不能同时传入密码"));
            }
            let (saved, password) = session.saved_login().await?;
            let missing =
                || UbaaError::authentication_required("当前账号没有已保存凭据，请在本机登录");
            let name = session.username().ok_or_else(missing)?;
            if !self.username.is_empty() && self.username.trim() != name {
                return Err(OpError::invalid("指定账号与已保存账号不符"));
            }
            let password = password.ok_or_else(missing)?;
            if !saved.auto_login {
                let terminal = prompt.take().ok_or_else(|| {
                    UbaaError::authentication_required("请在本机终端确认使用已保存的密码")
                })?;
                *prompt = Some(terminal.confirm_saved(name).await?);
            }
            (name.to_owned(), password, saved)
        } else {
            if self.username.trim().is_empty() || self.password.is_empty() {
                return Err(OpError::invalid("用户名和密码不能为空"));
            }
            let username = self.username.trim();
            let existing = if session.username() == Some(username) {
                session.saved_login().await?.0
            } else {
                LoginConsent::default()
            };
            (
                username.to_owned(),
                SecretValue::new(self.password),
                existing,
            )
        };
        if self.remember_password == Some(false) && self.auto_login == Some(true) {
            return Err(OpError::invalid("自动登录需要记住密码"));
        }
        let auto_login =
            self.remember_password != Some(false) && self.auto_login.unwrap_or(saved.auto_login);
        let consent = LoginConsent {
            remember: auto_login || self.remember_password.unwrap_or(saved.remember),
            auto_login,
            captcha_in_chat: self.captcha_in_chat.unwrap_or(saved.captcha_in_chat),
        };
        Ok((DualLoginInput { username, password }, consent))
    }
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
    let logout = session.revoke().await?;
    ctx.interactive().clear();
    let client = ctx.client()?;
    let _lease = session.listen(client.clone(), false);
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
