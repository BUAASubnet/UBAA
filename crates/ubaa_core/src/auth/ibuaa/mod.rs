//! 协调两条 CAS 路线共享的原生会话及账号票据。

mod client;
mod crypto;
mod reauth;
mod sso_bridge;
mod ticket_store;
mod wire;

use std::{
    path::Path,
    sync::{Arc, Mutex},
};
use tokio::sync::{Mutex as AsyncMutex, OnceCell};
use url::Url;
use uuid::Uuid;

use crate::{
    app_service::Surface,
    cache::CacheKey,
    domain::{AuthStatus, LoginInput, UserProfile},
    error::{ErrorCode, Result, UbaaError},
    ports::HttpTransport,
    runtime::ClientRuntime,
};

use super::AuthWorkflow;
use client::{IbuaaNativeClient, IbuaaSession, Ticket};
use ticket_store::{Binding, TicketStore};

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
    candidate: bool,
    binding: Option<Binding>,
    account: Option<Account>,
    device_id: Option<Uuid>,
    device_id_persisted: bool,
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
    native: Option<IbuaaNativeClient>,
    store: Option<TicketStore>,
    establish: AsyncMutex<()>,
    state: Mutex<State>,
}

#[derive(Default)]
pub(crate) struct SharedAttempt {
    initial: OnceCell<NativeResult<SessionAttempt>>,
    renewed: OnceCell<NativeResult<SessionAttempt>>,
}

impl IbuaaCoordinator {
    pub(crate) fn new(transport: Arc<dyn HttpTransport>, directory: &Path) -> Self {
        Self {
            native: Some(IbuaaNativeClient::new(transport)),
            store: Some(TicketStore::new(directory)),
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
                .or_else(|| {
                    state
                        .binding
                        .as_ref()
                        .filter(|binding| binding.account.eq_ignore_ascii_case(&current))
                        .map(|binding| binding.account.clone())
                })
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

    #[cfg(test)]
    pub(crate) fn has_ticket_binding(&self) -> bool {
        self.state.lock().unwrap().binding.is_some()
    }

    pub(crate) fn set_candidate(&self, value: bool) {
        let mut state = self.state.lock().expect("i 北航会话锁");
        state.candidate = value;
        if !value {
            self.persist_device_id(&mut state);
        }
    }

    pub(crate) fn bind_ticket_key(&self, account: Option<String>, key: Option<CacheKey>) {
        let mut state = self.state.lock().expect("i 北航会话锁");
        state.binding = account
            .filter(|account| !account.trim().is_empty())
            .zip(key)
            .map(|(account, key)| Binding::new(account, key));
        self.save_bound(&mut state);
    }

    pub(crate) fn reset_scope(&self, adopting_account: Option<&str>) {
        let mut state = self.state.lock().expect("i 北航会话锁");
        state.binding = None;
        if !state.account.as_ref().is_some_and(|account| {
            account.verified && adopting_account.is_some_and(|id| account.matches(id))
        }) {
            state.account = None;
        }
        state.revision = state.revision.wrapping_add(1);
    }

    pub(crate) fn discard_ticket_binding(&self) -> Result<()> {
        let mut state = self.state.lock().expect("i 北航会话锁");
        state.binding = None;
        state.revision = state.revision.wrapping_add(1);
        if state.candidate {
            return Ok(());
        }
        self.store.as_ref().map_or(Ok(()), TicketStore::delete)
    }

    pub(crate) fn clear_now(&self) -> Result<()> {
        let mut state = self.state.lock().expect("i 北航会话锁");
        self.clear_state(&mut state)
    }

    fn clear_state(&self, state: &mut State) -> Result<()> {
        state.binding = None;
        state.account = None;
        state.revision = state.revision.wrapping_add(1);
        if state.candidate {
            return Ok(());
        }
        self.store.as_ref().map_or(Ok(()), TicketStore::delete)
    }

    fn discard_wrong_password(&self, account: &str) {
        let mut state = self.state.lock().expect("i 北航会话锁");
        let matches_account = |stored: &str| stored.eq_ignore_ascii_case(account.trim());
        let owned = state
            .account
            .as_ref()
            .is_some_and(|owner| owner.matches(account))
            || state
                .binding
                .as_ref()
                .is_some_and(|binding| matches_account(&binding.account));
        if owned && self.clear_state(&mut state).is_err() {
            tracing::warn!("普通 SSO 拒绝凭据后无法删除 i 北航票据");
        }
    }

    fn persist_device_id(&self, state: &mut State) {
        if state.candidate || state.device_id_persisted {
            return;
        }
        let Some(id) = state.device_id.filter(|id| !id.is_nil()) else {
            return;
        };
        if let Some(store) = &self.store {
            if store.save_device_id(id).is_ok() {
                state.device_id_persisted = true;
            } else {
                tracing::warn!("无法保存 i 北航设备标识");
            }
        }
    }

    fn resolve_device_id(&self, state: &mut State, fallback_device_id: Option<Uuid>) -> Uuid {
        if let Some(id) = state.device_id.filter(|id| !id.is_nil()) {
            self.persist_device_id(state);
            return id;
        }
        if let Some(store) = &self.store {
            match store.load_device_id() {
                Ok(Some(id)) => {
                    state.device_id = Some(id);
                    state.device_id_persisted = true;
                    return id;
                }
                Ok(None) => {}
                Err(_) => tracing::warn!("无法读取 i 北航设备标识，将重新生成"),
            }
        }
        let id = fallback_device_id
            .filter(|id| !id.is_nil())
            .unwrap_or_else(Uuid::new_v4);
        state.device_id = Some(id);
        self.persist_device_id(state);
        id
    }

    pub(super) fn resolve_device_id_for_login(&self, fallback_device_id: Option<Uuid>) -> Uuid {
        let mut state = self.state.lock().expect("i 北航会话锁");
        self.resolve_device_id(&mut state, fallback_device_id)
    }

    fn save_bound(&self, state: &mut State) {
        self.persist_device_id(state);
        if let (Some(store), Some(binding), Some(account)) =
            (&self.store, &state.binding, &state.account)
            && account.matches(&binding.account)
            && store.save(binding, &account.ticket).is_err()
        {
            tracing::warn!("无法保存 i 北航票据");
        }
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
                self.store
                    .as_ref()
                    .zip(state.binding.as_ref())
                    .filter(|(_, binding)| binding.account == account)
                    .and_then(|(store, binding)| store.load(binding).ok().flatten())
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
                let device_id = self.resolve_device_id_for_login(fallback_device_id);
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
        if !state.device_id_persisted {
            self.resolve_device_id(&mut state, Some(session.ticket.device.id));
        }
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
        self.save_bound(&mut state);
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

    fn verify_account(&self, username: &str, profile: &UserProfile) {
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
        }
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
            .state
            .lock()
            .expect("i 北航会话锁")
            .binding
            .as_ref()
            .map(|binding| binding.account.clone());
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
            ibuaa.verify_account(credential.account(), &status.user);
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
