//! 长驻进程共享客户端，每次调用固定账号快照、期限和恢复目标。
use super::{OpError, OpKind, OpSpec, OpSuccess, auth::InteractiveLoginEntry};
use crate::{
    command::CommandControl,
    session::{Binding, ClientLease, Error, Session},
};
use serde_json::Value;
use std::{
    collections::HashMap,
    path::Path,
    sync::{Arc, Mutex, OnceLock},
};
use tokio::sync::Mutex as AsyncMutex;
use ubaa_core::facade::{
    AgendaStore, OfflineCache, RecoveryTarget, RoutedResult, UbaaClient, UbaaError,
    read_with_recovery, with_command_route_owner,
};

fn open_client(root: &Path) -> Result<UbaaClient, Error> {
    let client = UbaaClient::open(root)?;
    if let Some(service) = crate::app_service::open(root) {
        client.bind_app_service(Arc::new(service));
    }
    Ok(client)
}

type Factory = dyn Fn(&Path) -> Result<UbaaClient, Error> + Send + Sync;
type InteractiveLoginStore = Mutex<HashMap<String, Arc<InteractiveLoginEntry>>>;

#[derive(Clone)]
pub struct BoundClient {
    pub client: Arc<UbaaClient>,
    pub session: Session,
    mode: Binding,
    pub(super) lease: Arc<ClientLease>,
}

struct Shared {
    source: Session,
    open: Box<Factory>,
    serial: AsyncMutex<()>,
    bound: AsyncMutex<Option<BoundClient>>,
    interactive: InteractiveLoginStore,
}

#[derive(Clone)]
pub struct OperationContext {
    shared: Arc<Shared>,
    current: Option<Session>,
    delivery: Option<Arc<OnceLock<Session>>>,
    control: Option<CommandControl>,
    spec: Option<&'static OpSpec>,
    pub(crate) captcha_images: Option<Arc<OnceLock<Vec<String>>>>,
    pub(crate) login_prompt: Option<Arc<Mutex<Option<crate::input::LoginPrompt>>>>,
}

impl OperationContext {
    #[must_use]
    pub fn new(session: Session) -> Self {
        Self::with_factory(session, open_client)
    }
    pub fn with_factory(
        session: Session,
        open: impl Fn(&Path) -> Result<UbaaClient, Error> + Send + Sync + 'static,
    ) -> Self {
        Self {
            shared: Arc::new(Shared {
                source: session,
                open: Box::new(open),
                serial: AsyncMutex::default(),
                bound: AsyncMutex::default(),
                interactive: Mutex::default(),
            }),
            current: None,
            delivery: None,
            control: None,
            spec: None,
            captcha_images: None,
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
        Ok(Arc::new((self.shared.open)(self.root())?))
    }
    pub(super) fn interactive(
        &self,
    ) -> std::sync::MutexGuard<'_, HashMap<String, Arc<InteractiveLoginEntry>>> {
        self.shared
            .interactive
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }
    // 不让未提交的验证码和密码随常驻服务无限存活。
    pub(super) fn hold_login(&self, id: String, entry: Arc<InteractiveLoginEntry>) {
        self.interactive().insert(id.clone(), entry);
        let weak = Arc::downgrade(&self.shared);
        tokio::spawn(async move {
            tokio::time::sleep(std::time::Duration::from_mins(5)).await;
            if let Some(shared) = weak.upgrade() {
                let entry = shared
                    .interactive
                    .lock()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .remove(&id);
                if let Some(entry) = entry {
                    entry.cancel();
                }
            }
        });
    }

    async fn refresh(&self) -> Result<Session, OpError> {
        let session = self.shared.source.reopen().await?;
        self.interactive()
            .retain(|_, entry| entry.revision == session.revision());
        let mut cached = self.shared.bound.lock().await;
        if let Some(bound) = cached.as_ref() {
            if bound.session.same_binding(&session)
                && bound.session.guard().is_some_and(|g| g.check().is_ok())
            {
                return Ok(bound.session.clone());
            }
            if bound.session.revision() != session.revision()
                && let Some(guard) = bound.session.guard()
            {
                guard.revoke();
            }
            *cached = None;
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
        let interaction_id = if spec.id.starts_with("auth.interactive.") {
            args.get("session_id")
                .and_then(Value::as_str)
                .map(str::to_owned)
        } else {
            None
        };
        let mut started = false;
        let result = control
            .run(async {
                let _serial = if spec.id == "auth.interactive.cancel" {
                    None
                } else {
                    Some(self.shared.serial.lock().await)
                };
                let session = self.refresh().await?;
                let ctx = Arc::new(Self {
                    shared: self.shared.clone(),
                    current: Some(session.clone()),
                    delivery: self.delivery.clone(),
                    control: Some(control.clone()),
                    spec: Some(spec),
                    captcha_images: self.captcha_images.clone(),
                    login_prompt: self.login_prompt.clone(),
                });
                let execute = (spec.execute)(ctx, args);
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
                if let Err(error) = session.transaction(|_, _| Ok(())).await {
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
            Err(reason) => {
                if started
                    && let Some(id) = interaction_id
                    && let Some(entry) = self.interactive().remove(&id)
                {
                    entry.cancel();
                }
                Err(reason.into())
            }
        }
    }

    /// # Errors
    /// 未登录、代次过期或绑定所需的账号材料不可用时失败。
    pub async fn bind_online(&self, mode: Binding) -> Result<BoundClient, OpError> {
        let session = self.session().await?;
        if !session.can_restore() {
            return Err(UbaaError::authentication_required("请先登录").into());
        }
        let mut cached = self.shared.bound.lock().await;
        if mode != Binding::Sync
            && let Some(bound) = cached.as_mut().filter(|b| b.session.same_binding(&session))
        {
            // 预检和提交共享 Core 持有的目标、校区偏好与邮箱代次。
            if mode == Binding::Write && bound.mode == Binding::Read {
                session.bind_cache(&bound.client, Binding::Write).await?;
                bound.mode = Binding::Write;
            }
            return Ok(BoundClient {
                session,
                ..bound.clone()
            });
        }
        let client = self.client()?;
        session.bind_online(&client, mode).await?;
        // 监听器随客户端存活，不沿用首次请求的截止时间。
        let base = self.current.clone().unwrap_or_else(|| session.clone());
        let bound = BoundClient {
            lease: Arc::new(base.listen(client.clone(), true)),
            client,
            session: base,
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
            read_with_recovery(client, recovery, || f(client.clone())).await?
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
