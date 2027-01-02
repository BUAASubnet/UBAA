//! 长驻进程共享客户端，每次调用固定账号快照、期限和恢复目标。
use super::{OpError, OpKind, OpSpec, OpSuccess};
use crate::{
    command::CommandControl,
    session::{Binding, ClientLease, Error, Session},
};
use serde_json::Value;
use std::{
    path::Path,
    sync::{Arc, Mutex, OnceLock},
};
use tokio::sync::Mutex as AsyncMutex;
use ubaa_core::facade::{
    AgendaStore, OfflineCache, RecoveryTarget, RoutedResult, UbaaClient, UbaaError,
    read_with_recovery, with_command_route_owner,
};

fn open_client(
    root: &Path,
    mut options: ubaa_core::facade::ClientOptions,
) -> Result<UbaaClient, Error> {
    if let Some(service) = crate::app_service::open(root) {
        options.app_service = Some(ubaa_core::facade::app_service::ClientAppService::Full(
            Arc::new(service),
        ));
    }
    let client = UbaaClient::open_with_options(options)?;
    client.set_ibuaa_surface(ubaa_core::facade::app_service::Surface::Command);
    Ok(client)
}

type Factory = dyn Fn(ubaa_core::facade::ClientOptions) -> Result<UbaaClient, Error> + Send + Sync;

#[derive(Clone)]
pub struct BoundClient {
    pub client: Arc<UbaaClient>,
    pub session: Session,
    cache: Option<OfflineCache>,
    mode: Binding,
    pub(super) lease: Arc<ClientLease>,
}
impl BoundClient {
    fn release(&self) {
        self.client.unbind_repository();
        if let Some(cache) = &self.cache {
            let _ = cache.close();
        }
    }
}

struct Shared {
    source: Session,
    open: Box<Factory>,
    serial: AsyncMutex<()>,
    bound: AsyncMutex<Option<BoundClient>>,
}

#[derive(Clone)]
pub struct OperationContext {
    shared: Arc<Shared>,
    current: Option<Session>,
    // 仅在一次调用内保留本次使用的客户端，交付前检查可能尚未消费的恢复事件。
    used_lease: OnceLock<Arc<ClientLease>>,
    delivery: Option<Arc<OnceLock<Session>>>,
    control: Option<CommandControl>,
    spec: Option<&'static OpSpec>,
    pub(crate) passphrase: Option<Arc<zeroize::Zeroizing<String>>>,
    pub(crate) login_prompt: Option<Arc<Mutex<Option<crate::input::LoginPrompt>>>>,
}

impl OperationContext {
    #[must_use]
    pub fn new(session: Session) -> Self {
        let root = session.root().to_owned();
        Self::with_factory(session, move |options| open_client(&root, options))
    }
    pub fn with_factory(
        session: Session,
        open: impl Fn(ubaa_core::facade::ClientOptions) -> Result<UbaaClient, Error>
        + Send
        + Sync
        + 'static,
    ) -> Self {
        Self {
            shared: Arc::new(Shared {
                source: session,
                open: Box::new(open),
                serial: AsyncMutex::default(),
                bound: AsyncMutex::default(),
            }),
            current: None,
            used_lease: OnceLock::new(),
            delivery: None,
            control: None,
            spec: None,
            passphrase: None,
            login_prompt: None,
        }
    }
    #[must_use]
    pub fn with_control(&self, control: CommandControl) -> Self {
        Self {
            control: Some(control),
            ..self.clone()
        }
    }
    // 桌面输出和安装级统计沿用操作实际绑定的账号，不重新选择当前账号。
    pub(crate) fn with_delivery(mut self, delivery: Arc<OnceLock<Session>>) -> Self {
        self.delivery = Some(delivery);
        self
    }
    pub(super) fn record_session(&self, session: &Session) {
        if let Some(delivery) = &self.delivery {
            let _ = delivery.set(session.clone());
        }
    }
    #[must_use]
    pub fn root(&self) -> &Path {
        self.shared.source.root()
    }
    #[must_use]
    pub fn recovery_target(&self) -> Option<RecoveryTarget> {
        self.spec.and_then(|spec| spec.recovery_target)
    }
    pub(super) fn client(&self) -> Result<Arc<UbaaClient>, OpError> {
        Ok(Arc::new((self.shared.open)(
            ubaa_core::facade::ClientOptions::default(),
        )?))
    }
    pub(super) fn logout_client(
        &self,
        logout: &crate::session::Logout,
    ) -> Result<Arc<UbaaClient>, OpError> {
        Ok(Arc::new((self.shared.open)(
            ubaa_core::facade::ClientOptions {
                sessions: Arc::new(logout.routes.clone().unwrap_or_default()),
                enable_ibuaa: false,
                ..Default::default()
            },
        )?))
    }
    pub(super) async fn drop_bound(&self) {
        if let Some(bound) = self.shared.bound.lock().await.take() {
            bound.release();
        }
    }
    async fn refresh(&self) -> Result<Session, OpError> {
        let session = self.shared.source.reopen().await?;
        let mut cached = self.shared.bound.lock().await;
        if let Some(bound) = cached.as_ref() {
            let reusable = bound.session.same_binding(&session)
                && bound.session.guard().is_some_and(|g| g.check().is_ok())
                && !bound.client.is_session_conflicted();
            let current = if reusable {
                let client = Arc::clone(&bound.client);
                tokio::task::spawn_blocking(move || client.is_session_current())
                    .await
                    .unwrap_or(false)
            } else {
                false
            };
            if current {
                return Ok(bound.session.clone());
            }
            if bound.session.revision() != session.revision()
                && let Some(guard) = bound.session.guard()
            {
                guard.revoke();
            }
            if let Some(old) = cached.take() {
                old.release();
            }
        }
        Ok(session)
    }
    /// # Errors
    /// 无法核对账号材料时失败。
    pub async fn session(&self) -> Result<Session, OpError> {
        let session = match &self.current {
            Some(session) => session.clone(),
            None => self.refresh().await?,
        };
        Ok(if let Some(control) = &self.control {
            session.controlled(control.clone())
        } else {
            session
        })
    }
    pub(crate) async fn dispatch(
        &self,
        spec: &'static OpSpec,
        args: Value,
    ) -> Result<OpSuccess, OpError> {
        let control = self.control.clone().unwrap_or_default();
        let write = matches!(spec.kind, OpKind::SchoolWrite | OpKind::MailWrite);
        let mut started = false;
        let result = control
            .run(async {
                let _serial = self.shared.serial.lock().await;
                let session = self.refresh().await?;
                let ctx = Arc::new(Self {
                    shared: self.shared.clone(),
                    current: Some(session.clone()),
                    used_lease: OnceLock::new(),
                    delivery: self.delivery.clone(),
                    control: Some(control.clone()),
                    spec: Some(spec),
                    passphrase: self.passphrase.clone(),
                    login_prompt: self.login_prompt.clone(),
                });
                let execute = (spec.execute)(ctx.clone(), args);
                started = true;
                if spec.kind == OpKind::Auth {
                    return execute.await;
                }
                self.record_session(&session);
                let result =
                    if let Some(owner) = session.username().filter(|_| session.can_restore()) {
                        with_command_route_owner(owner.to_owned(), execute).await
                    } else {
                        execute.await
                    };
                if let Err(error) = session.check_delivery(ctx.used_lease.get()).await {
                    if write
                        && (result.is_ok() || result.as_ref().is_err_and(|e| e.outcome_unknown))
                    {
                        return Err(UbaaError::outcome_unknown(
                            "账号已变化，写入结果未知，请先只读核对",
                        )
                        .into());
                    }
                    return Err(error.into());
                }
                result
            })
            .await;
        match result {
            Ok(result) => result,
            Err(_) if write && started => {
                Err(UbaaError::outcome_unknown("写入中断，结果未知，请先只读核对").into())
            }
            Err(reason) => Err(reason.into()),
        }
    }

    /// # Errors
    /// 未登录、代次过期或绑定所需的账号材料不可用时失败。
    pub async fn bind_online(&self, mode: Binding) -> Result<BoundClient, OpError> {
        let bound = self.bind(mode).await?;
        if self.current.is_some() {
            self.used_lease.get_or_init(|| bound.lease.clone());
        }
        Ok(bound)
    }

    async fn bind(&self, mode: Binding) -> Result<BoundClient, OpError> {
        let session = self.session().await?;
        if !session.can_restore() {
            return Err(super::auth::terminal_required(None));
        }
        let mut cached = self.shared.bound.lock().await;
        if cached
            .as_ref()
            .is_some_and(|b| b.client.is_session_conflicted())
            && let Some(old) = cached.take()
        {
            old.release();
        }
        if mode != Binding::Sync
            && let Some(bound) = cached.as_mut().filter(|b| b.session.same_binding(&session))
        {
            // 预检和提交共享 Core 持有的目标、校区偏好与邮箱代次。
            if mode == Binding::Write && bound.mode == Binding::Read {
                if let Some(cache) = session.bind_cache(&bound.client, Binding::Write).await? {
                    bound.cache = Some(cache);
                }
                bound.mode = Binding::Write;
            }
            session
                .refresh_user_prefs(&bound.client, bound.cache.as_ref())
                .await?;
            return Ok(BoundClient {
                session,
                ..bound.clone()
            });
        }
        let client = Arc::new((self.shared.open)(session.online_options().await?)?);
        let cache = session.bind_online(&client, mode).await?;
        // 共享客户端不沿用首次请求的截止时间。
        let base = self.current.clone().unwrap_or_else(|| session.clone());
        let bound = BoundClient {
            lease: Arc::new(base.listen(client.clone())),
            client,
            session: base,
            cache,
            mode,
        };
        if mode != Binding::Sync {
            *cached = Some(bound.clone());
        }
        Ok(BoundClient { session, ..bound })
    }

    /// # Errors
    /// 绑定、读取或账号交付检查失败时返回错误。
    pub async fn run_routed_read<T, F, Fut>(&self, mut f: F) -> Result<OpSuccess<T>, OpError>
    where
        F: FnMut(Arc<UbaaClient>) -> Fut + Send,
        Fut: Future<Output = RoutedResult<T>> + Send,
    {
        let recovery = self.recovery_target();
        if self.spec.is_some_and(|s| {
            !s.kind.is_read_only() || (recovery.is_some() && !s.kind.allows_read_recovery())
        }) {
            return Err(OpError::internal("操作与读取恢复目标不匹配"));
        }
        let bound = self.bind_online(Binding::Read).await?;
        let client = &bound.client;
        let value = if recovery.is_some() {
            read_with_recovery(client, recovery, || f(client.clone()))
                .await
                .map_err(|failure| {
                    // 读取恢复保留最初的业务错误，人工验证码原因由 Core 的恢复状态提供。
                    if failure.error.is_captcha_required()
                        || (failure.error.code
                            == ubaa_core::facade::ErrorCode::AuthenticationRequired
                            && !failure.error.is_shared_account_conflict()
                            && client.l0_cooldown_reason().as_deref()
                                == Some("l0b_captcha_required"))
                    {
                        return super::auth::terminal_required(self.spec.map(|spec| spec.id));
                    }
                    OpError::from(failure)
                })?
        } else {
            f(client.clone()).await?
        };
        Ok(value.into())
    }
    /// # Errors
    /// 写入只执行一次，结果未知时必须先核对。
    pub async fn run_routed_write<T, Fut>(
        &self,
        f: impl FnOnce(Arc<UbaaClient>) -> Fut,
    ) -> Result<OpSuccess<T>, OpError>
    where
        Fut: Future<Output = RoutedResult<T>>,
    {
        let bound = self
            .bind_online(Binding::Write)
            .await
            .map_err(OpError::no_retry)?;
        f(bound.client)
            .await
            .map(Into::into)
            .map_err(|e| OpError::from(e).no_retry())
    }
    async fn mail<T, Fut>(
        &self,
        mode: Binding,
        f: impl FnOnce(Arc<UbaaClient>, i64) -> Fut,
    ) -> Result<OpSuccess<T>, OpError>
    where
        Fut: Future<Output = ubaa_core::facade::Result<T>>,
    {
        let bound = self.bind_online(mode).await?;
        let status = bound.client.mail_binding_status();
        if !status.bound {
            return Err(UbaaError::authentication_required("请先绑定邮箱").into());
        }
        Ok(OpSuccess::new(f(bound.client, status.binding_epoch).await?))
    }
    /// # Errors
    /// 邮箱未绑定或 IMAP 读取失败时返回错误。
    pub async fn run_mail_read<T, Fut>(
        &self,
        f: impl FnOnce(Arc<UbaaClient>, i64) -> Fut,
    ) -> Result<OpSuccess<T>, OpError>
    where
        Fut: Future<Output = ubaa_core::facade::Result<T>>,
    {
        self.mail(Binding::Read, f).await
    }
    /// # Errors
    /// 邮箱未绑定或写入失败时返回错误，不重试。
    pub async fn run_mail_write<T, Fut>(
        &self,
        f: impl FnOnce(Arc<UbaaClient>, i64) -> Fut,
    ) -> Result<OpSuccess<T>, OpError>
    where
        Fut: Future<Output = ubaa_core::facade::Result<T>>,
    {
        self.mail(Binding::Write, f)
            .await
            .map_err(OpError::no_retry)
    }
    /// # Errors
    /// 未登记或日程库不可用时失败。
    pub async fn open_agenda(&self) -> Result<AgendaStore, OpError> {
        let session = self.session().await?;
        if !session.can_restore() {
            return Err(UbaaError::authentication_required("请先登录").into());
        }
        Ok(session.agenda()?)
    }
    /// # Errors
    /// 账号、密钥或学校缓存不可用时失败。
    pub async fn open_school_cache(&self) -> Result<OfflineCache, OpError> {
        let session = self.session().await?;
        if !session.can_restore() {
            return Err(UbaaError::authentication_required("请先登录").into());
        }
        Ok(session.school_cache(self.client()?.as_ref()).await?)
    }
}
