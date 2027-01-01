//! 协调两条 CAS 路线共享的原生会话及账号票据。

mod client;
mod crypto;
mod reauth;
mod sso_bridge;

mod wire;

use std::sync::{Arc, Mutex};
use tokio::sync::{Mutex as AsyncMutex, OnceCell};
use url::Url;
use uuid::Uuid;

use crate::{
    app_service::Surface,
    domain::{AuthStatus, LoginInput, UserProfile},
    error::{ErrorCode, Result, UbaaError},
    ports::HttpTransport,
    runtime::ClientRuntime,
    session::{IbuaaSessionSnapshot, SessionCoordinator},
};

use super::AuthWorkflow;
use client::{IbuaaNativeClient, IbuaaSession, Ticket};

#[derive(Clone, Debug)]
enum NativeError {
    Invalid,
    Rejected(i32),
    UnsupportedIntegrity,
    TicketUnavailable,
    Transport(UbaaError),
    Bridge(UbaaError),
    Stopped(UbaaError),
}

type NativeResult<T> = std::result::Result<T, NativeError>;

impl NativeError {
    fn into_error(self) -> UbaaError {
        match self {
            Self::Stopped(error) | Self::Transport(error) | Self::Bridge(error) => error,
            Self::Rejected(code) => {
                super::upstream_changed(format!("i 北航原生服务返回状态 {code}"))
            }
            Self::UnsupportedIntegrity => {
                super::upstream_changed("i 北航原生响应使用未支持的完整性密钥")
            }
            Self::Invalid | Self::TicketUnavailable => {
                super::upstream_changed("i 北航原生响应或票据无效")
            }
        }
    }
}

impl From<UbaaError> for NativeError {
    fn from(error: UbaaError) -> Self {
        Self::Bridge(error)
    }
}

#[derive(Clone, Copy)]
enum Credential<'a> {
    Password(&'a LoginInput),
    Ticket(&'a str),
}

impl<'a> Credential<'a> {
    fn account(self) -> &'a str {
        match self {
            Self::Password(input) => input.username.trim(),
            Self::Ticket(account) => account,
        }
    }
}

#[derive(Default)]
struct State {
    account: Option<Account>,
    device_id: Option<Uuid>,

    revision: u64,
}

struct Account {
    id: String,
    ticket: Arc<Ticket>,
    session: Option<Arc<IbuaaSession>>,
    verified: bool,
    alias: Option<String>,
}

impl Account {
    fn matches(&self, id: &str) -> bool {
        let id = id.trim();
        self.id.eq_ignore_ascii_case(id)
            || self
                .alias
                .as_deref()
                .is_some_and(|alias| alias.eq_ignore_ascii_case(id))
    }
}

#[derive(Clone)]
struct SessionAttempt {
    session: Arc<IbuaaSession>,
    cached: bool,
}

#[derive(Default)]
pub(crate) struct IbuaaCoordinator {
    user: Mutex<Option<crate::sync::UserDb>>,
    native: Option<IbuaaNativeClient>,
    sessions: Option<SessionCoordinator>,
    establish: AsyncMutex<()>,
    state: Mutex<State>,
}

#[derive(Default)]
pub(crate) struct SharedAttempt {
    initial: OnceCell<NativeResult<SessionAttempt>>,
    renewed: OnceCell<NativeResult<SessionAttempt>>,
}

impl IbuaaCoordinator {
    pub(crate) fn new(transport: Arc<dyn HttpTransport>, sessions: SessionCoordinator) -> Self {
        Self {
            native: Some(IbuaaNativeClient::new(transport)),
            sessions: Some(sessions),
            ..Self::default()
        }
    }

    pub(crate) const fn enabled(&self) -> bool {
        self.native.is_some()
    }

    pub(crate) fn set_surface(&self, surface: Surface) {
        if let Some(native) = &self.native {
            native.set_surface(surface);
        }
    }

    pub(crate) fn disabled() -> Self {
        Self::default()
    }

    /// 以当前路线已确认的账号执行原生命令 131。
    pub(crate) async fn authorize_oauth_url(
        &self,
        runtime: &ClientRuntime,
        authorization_url: &Url,
    ) -> Result<Url> {
        check_scope(runtime)?;
        let authentication_required = || {
            UbaaError::authentication_required("扫码签到需要 i 北航原生会话，请重新登录后重试")
                .with_diagnostic("ibuaa_native", "native_session_unavailable")
        };
        let current = runtime.account_name().ok_or_else(authentication_required)?;
        let account = {
            let state = self.state.lock().expect("i 北航会话锁");
            state
                .account
                .as_ref()
                .filter(|account| account.verified && account.matches(&current))
                .map(|account| account.id.clone())
                .or_else(|| self.stored(&current).map(|s| s.account))
        }
        .filter(|_| self.enabled())
        .ok_or_else(authentication_required)?;
        let credential = Credential::Ticket(&account);
        let result = match self.session(runtime, credential).await {
            Ok(attempt) => {
                self.authorize(runtime, credential, None, &attempt, authorization_url)
                    .await
            }
            Err(error) => Err(error),
        };
        result.map_err(|error| match error {
            NativeError::TicketUnavailable | NativeError::Rejected(_) => authentication_required(),
            error @ (NativeError::Invalid
            | NativeError::UnsupportedIntegrity
            | NativeError::Transport(_)
            | NativeError::Bridge(_)
            | NativeError::Stopped(_)) => error.into_error(),
        })
    }

    pub(crate) fn reset_scope(&self, adopting_account: Option<&str>) {
        let mut state = self.state.lock().expect("i 北航会话锁");

        if !state.account.as_ref().is_some_and(|account| {
            account.verified && adopting_account.is_some_and(|id| account.matches(id))
        }) {
            state.account = None;
            state.device_id = None;
        }
        if let Some(id) = adopting_account
            && let Some(sessions) = &self.sessions
            && sessions.clear_ibuaa_if_mismatch(id).is_err()
        {
            tracing::warn!("无法撤销身份不符的原生票据");
        }
        state.revision = state.revision.wrapping_add(1);
    }

    pub(crate) fn clear_now(&self) -> Result<()> {
        let mut state = self.state.lock().expect("i 北航会话锁");
        self.clear_state(&mut state)
    }

    fn clear_state(&self, state: &mut State) -> Result<()> {
        state.account = None;
        state.device_id = None;
        state.revision = state.revision.wrapping_add(1);
        self.sessions
            .as_ref()
            .map_or(Ok(()), |sessions| sessions.save_ibuaa(None))
    }

    fn stored(&self, id: &str) -> Option<IbuaaSessionSnapshot> {
        self.sessions.as_ref()?.ibuaa().filter(|s| {
            s.account.eq_ignore_ascii_case(id)
                || s.alias
                    .as_ref()
                    .is_some_and(|alias| alias.eq_ignore_ascii_case(id))
        })
    }

    fn discard_wrong_password(&self, id: &str) {
        let mut state = self.state.lock().expect("i 北航会话锁");
        if (state.account.as_ref().is_some_and(|a| a.matches(id))
            || self
                .sessions
                .as_ref()
                .is_some_and(|sessions| sessions.has_matching_ibuaa(id)))
            && self.clear_state(&mut state).is_err()
        {
            tracing::warn!("无法清除已拒绝的原生票据");
        }
    }
    pub(crate) fn bind_user(
        &self,
        db: crate::sync::UserDb,
        id: &str,
    ) -> crate::cache::CacheResult<()> {
        {
            let initial = self
                .state
                .lock()
                .expect("i 北航会话锁")
                .account
                .as_ref()
                .filter(|a| a.verified && a.matches(id))
                .map(|a| a.ticket.device.id);
            if initial.is_some() {
                db.resolve_ibuaa_device(initial)?;
            }
        }
        *self.user.lock().expect("账号库锁") = Some(db);
        Ok(())
    }
    pub(crate) fn unbind_user(&self) {
        self.user.lock().expect("账号库锁").take();
    }
    fn resolve_device_id_for_login(&self, previous: Option<Uuid>) -> Uuid {
        let mut state = self.state.lock().expect("i 北航会话锁");
        *state
            .device_id
            .get_or_insert_with(|| previous.unwrap_or_else(Uuid::new_v4))
    }
    fn save_verified(&self, account: &Account) -> Result<()> {
        let Some(sessions) = &self.sessions else {
            return Ok(());
        };
        let ticket = &account.ticket;
        sessions.save_ibuaa(Some(IbuaaSessionSnapshot {
            account: account.id.clone(),
            alias: account.alias.clone(),
            user_id: ticket.device.user_id,
            corp_id: ticket.device.corp_id,
            device_id: ticket.device.id,
            tgt: ticket.tgt.clone(),
            key: zeroize::Zeroizing::new(*ticket.key.as_bytes()),
        }))
    }

    async fn session(
        &self,
        runtime: &ClientRuntime,
        credential: Credential<'_>,
    ) -> NativeResult<SessionAttempt> {
        let native = self.native.as_ref().ok_or(NativeError::Invalid)?;
        let _establish = self.establish.lock().await;
        check_scope(runtime).map_err(NativeError::Stopped)?;
        let account = credential.account().to_ascii_uppercase();
        let verify_password = runtime.isolated_login_username().is_some()
            && matches!(credential, Credential::Password(_));
        let (revision, ticket) = {
            let state = self.state.lock().expect("i 北航会话锁");
            let owned = state
                .account
                .as_ref()
                .filter(|owner| owner.matches(&account));
            if !verify_password
                && let Some(session) = owned.and_then(|owner| owner.session.as_ref())
            {
                return Ok(SessionAttempt {
                    session: session.clone(),
                    cached: true,
                });
            }
            let ticket = owned.map(|owner| owner.ticket.clone()).or_else(|| {
                let saved = self.stored(&account)?;
                Ticket::new(
                    client::Device {
                        user_id: saved.user_id,
                        corp_id: saved.corp_id,
                        id: saved.device_id,
                    },
                    &saved.tgt,
                    &*saved.key,
                )
                .ok()
                .map(Arc::new)
            });
            (state.revision, ticket)
        };
        let fallback_device_id = ticket.as_ref().map(|ticket| ticket.device.id);
        let renewed = if !verify_password && let Some(ticket) = ticket {
            native.renew_with_tgt(runtime, ticket).await
        } else {
            Err(NativeError::TicketUnavailable)
        };
        let session = match (renewed, credential) {
            (
                Err(NativeError::Rejected(_) | NativeError::TicketUnavailable),
                Credential::Password(input),
            ) => {
                let device_id = if let Some(user) = self.user.lock().expect("账号库锁").as_ref()
                {
                    user.resolve_ibuaa_device(fallback_device_id).map_err(|e| {
                        NativeError::Stopped(UbaaError::cache_busy().with_cache_error(e))
                    })?
                } else {
                    self.resolve_device_id_for_login(fallback_device_id)
                };
                native
                    .login_with_password(runtime, input, device_id)
                    .await?
            }
            (result, _) => result?,
        };
        check_scope(runtime).map_err(NativeError::Stopped)?;
        crate::facade::AccountFence::check_delivery(runtime.account_fence.as_ref())
            .map_err(NativeError::Stopped)?;
        let session = Arc::new(session);
        let mut state = self.state.lock().expect("i 北航会话锁");
        if state.revision != revision {
            return Err(NativeError::Stopped(UbaaError::shared_account_conflict()));
        }
        state.device_id = Some(session.ticket.device.id);
        if let Some(owner) = state.account.as_mut()
            && owner.matches(&account)
            && Arc::ptr_eq(&owner.ticket, &session.ticket)
        {
            // TGT 续期沿用同一原生身份及 CAS 验票得到的账号别名。
            owner.session = Some(session.clone());
        } else {
            state.account = Some(Account {
                id: account,
                ticket: session.ticket.clone(),
                session: Some(session.clone()),
                verified: false,
                alias: None,
            });
        }

        Ok(SessionAttempt {
            session,
            cached: false,
        })
    }

    async fn authorize(
        &self,
        runtime: &ClientRuntime,
        credential: Credential<'_>,
        shared: Option<&SharedAttempt>,
        attempt: &SessionAttempt,
        url: &Url,
    ) -> NativeResult<Url> {
        match self.authorize_session(runtime, &attempt.session, url).await {
            Err(NativeError::Rejected(_)) if attempt.cached => {
                let renewed = if let Some(shared) = shared {
                    shared
                        .renewed
                        .get_or_init(|| self.session(runtime, credential))
                        .await
                        .clone()
                } else {
                    self.session(runtime, credential).await
                }?;
                self.authorize_session(runtime, &renewed.session, url).await
            }
            result => result,
        }
    }

    async fn authorize_session(
        &self,
        runtime: &ClientRuntime,
        session: &Arc<IbuaaSession>,
        url: &Url,
    ) -> NativeResult<Url> {
        let native = self.native.as_ref().ok_or(NativeError::Invalid)?;
        let result = native.authorize(runtime, session, url).await;
        if matches!(result, Err(NativeError::Rejected(_))) {
            check_scope(runtime).map_err(NativeError::Stopped)?;
            let mut state = self.state.lock().expect("i 北航会话锁");
            if let Some(account) = &mut state.account
                && account
                    .session
                    .as_ref()
                    .is_some_and(|current| Arc::ptr_eq(current, session))
            {
                account.session = None;
            }
        }
        result
    }

    fn verify_account(&self, username: &str, profile: &UserProfile) -> Result<()> {
        let mut state = self.state.lock().expect("i 北航会话锁");
        if let Some(account) = &mut state.account
            && account.matches(username)
        {
            account.verified = true;
            account.alias = [profile.school_id.as_deref(), profile.username.as_deref()]
                .into_iter()
                .flatten()
                .map(str::trim)
                .find(|id| !id.is_empty() && !account.id.eq_ignore_ascii_case(id))
                .map(str::to_ascii_uppercase);
            self.save_verified(account)?;
        }
        Ok(())
    }

    pub(crate) async fn recover_bound_ticket(
        &self,
        runtime: &mut ClientRuntime,
        auth: &mut AuthWorkflow,
    ) -> Result<Option<AuthStatus>> {
        let retains_session = runtime
            .account_fence
            .as_ref()
            .is_some_and(crate::facade::AccountFence::retains_session);
        if !retains_session {
            return Ok(None);
        }
        let account = self
            .sessions
            .as_ref()
            .and_then(SessionCoordinator::ibuaa_account);
        let Some(account) = account else {
            return Ok(None);
        };
        let attempt = runtime.begin_diagnostic_verification(runtime.diagnostics().generation());
        let status = attempt
            .scope(login_via_ibuaa(
                runtime,
                auth,
                self,
                Credential::Ticket(&account),
                None,
            ))
            .await?;
        if let Some(status) = &status {
            runtime.confirm_diagnostic_identity(attempt, &status.user, || true);
        }
        Ok(status)
    }

    // 外层错误终止整次登录，内层结果仅属于当前路线。
    pub(crate) async fn login(
        &self,
        runtime: &mut ClientRuntime,
        auth: &mut AuthWorkflow,
        input: LoginInput,
        automatic: bool,
        shared: Option<&SharedAttempt>,
    ) -> Result<Result<UserProfile>> {
        if let Some(status) =
            login_via_ibuaa(runtime, auth, self, Credential::Password(&input), shared).await?
        {
            return Ok(Ok(status.user));
        }
        let account = input.username.clone();
        let result = if automatic {
            auth.login_automatically(runtime, input).await
        } else {
            auth.login(runtime, input).await
        };
        if result
            .as_ref()
            .is_ok_and(|profile| !profile.matches_account(&account))
        {
            runtime.clear_with(|| auth.clear())?;
            return Ok(Err(UbaaError::authentication_required(
                "SSO 身份与所请求账号不一致",
            )
            .with_auth_reason(crate::error::AuthReason::IdentityMismatch)));
        }
        if self.enabled()
            && let Err(error) = &result
        {
            check_scope(runtime)?;
            if is_terminal(error) {
                return Err(error.clone());
            }
            let account_fence = runtime.account_fence.clone();
            if error.code == ErrorCode::InvalidCredentials
                && runtime.isolated_login_username().is_none()
            {
                crate::facade::AccountFence::check_delivery(account_fence.as_ref())?;
                self.discard_wrong_password(&account);
            }
        }
        Ok(result)
    }
}

async fn login_via_ibuaa(
    runtime: &mut ClientRuntime,
    auth: &mut AuthWorkflow,
    ibuaa: &IbuaaCoordinator,
    credential: Credential<'_>,
    shared: Option<&SharedAttempt>,
) -> Result<Option<AuthStatus>> {
    if ibuaa.native.is_none()
        || credential.account().is_empty()
        || matches!(credential, Credential::Password(input) if input.password.expose_secret().is_empty())
    {
        return Ok(None);
    }
    check_scope(runtime)?;
    let session = if let Some(shared) = shared {
        shared
            .initial
            .get_or_init(|| ibuaa.session(runtime, credential))
            .await
            .clone()
    } else {
        ibuaa.session(runtime, credential).await
    };
    check_scope(runtime)?;
    let attempt = match session {
        Ok(attempt) => attempt,
        Err(error) => return login_failure(credential, error),
    };
    let rollback = runtime.begin_auth_cookie_rollback();
    match sso_bridge::bridge(rollback.runtime, auth, ibuaa, credential, shared, &attempt).await {
        Ok(status) => {
            rollback.commit();
            ibuaa.verify_account(credential.account(), &status.user)?;
            Ok(Some(status))
        }
        Err(NativeError::Stopped(error)) => Err(error),
        Err(error) => {
            drop(rollback);
            check_scope(runtime)?;
            login_failure(credential, error)
        }
    }
}

// 只有已持有密码时才可在原生传输失败后改走普通 SSO。
fn login_failure(credential: Credential<'_>, error: NativeError) -> Result<Option<AuthStatus>> {
    match error {
        NativeError::Stopped(error) => Err(error),
        NativeError::Transport(error) if matches!(credential, Credential::Ticket(_)) => Err(error),
        NativeError::Bridge(error) if error.is_transient_transport_error() => Err(error),
        error => {
            let error = error.into_error();
            if is_terminal(&error) {
                Err(error)
            } else {
                Ok(None)
            }
        }
    }
}

pub(super) fn check_scope(runtime: &ClientRuntime) -> Result<()> {
    runtime.check_authentication_scope()?;
    runtime.check_school_requests()?;
    runtime.ensure_session_revision()
}

fn is_terminal(error: &UbaaError) -> bool {
    matches!(
        error.code,
        ErrorCode::UpdateRequired | ErrorCode::InvalidInput
    ) || error.is_session_conflict()
        || error.is_shared_account_conflict()
        || error.is_client_closed()
}

#[cfg(test)]
#[test]
fn 静默票据传输故障保留原错误且不请求密码() {
    let error = UbaaError::network_error("合成原生传输故障");
    let result = login_failure(
        Credential::Ticket("fixture"),
        NativeError::Transport(error.clone()),
    );
    assert_eq!(result.unwrap_err(), error);
}
