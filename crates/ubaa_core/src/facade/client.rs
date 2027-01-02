//! `UbaaClient` 全 `&self` 并发门面入口。

use std::path::Path;
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, AtomicU64, Ordering},
};
use std::time::{Duration, SystemTime};

use zeroize::Zeroizing;

use super::app_service::ClientAppService;
use crate::auth::ibuaa::IbuaaCoordinator;
use crate::auth::tree::AuthTree;
use crate::connection::{CachingGatewayProbe, GatewayProbe, NetworkState, SystemGatewayProbe};
use crate::domain::{ConnectionMode, RoutePolicy};
use crate::error::{InitializationFailure, Result};
use crate::events::{CoreEventBus, CoreEventReceiver};
use crate::ports::{HttpTransport, ReqwestTransport};
use crate::repository::Repository;
use crate::routing::RoutingEngine;
use crate::runtime::ClientRuntime;
use crate::runtime::session_state::RouteSessionState;
use crate::session::{
    EncryptedFileSessionStore, MemorySessionStore, SessionCoordinator, SessionStore,
};
use crate::transport::{CancellationToken, RequestContext, TransportHub};

#[derive(Clone, Copy, Default, Eq, PartialEq)]
pub enum RuntimeMode {
    #[default]
    Foreground,
    BackgroundIsolated,
    Tool,
}

pub trait CredentialProvider: Send + Sync {
    /// 扩展进程可禁止自动登录时取图和加载识别模型。
    fn allows_ocr(&self) -> bool {
        true
    }
    fn password(&self, username: &str) -> Option<Zeroizing<String>>;
}

pub struct ClientOptions {
    pub mode: RuntimeMode,
    pub sessions: Arc<dyn SessionStore>,
    pub route_pin: Option<ConnectionMode>,
    pub enable_ibuaa: bool,
    pub credentials: Option<Arc<dyn CredentialProvider>>,
    pub app_service: Option<ClientAppService>,
}
impl Default for ClientOptions {
    fn default() -> Self {
        Self {
            mode: RuntimeMode::Foreground,
            sessions: Arc::new(MemorySessionStore::default()),
            route_pin: None,
            enable_ibuaa: true,
            credentials: None,
            app_service: None,
        }
    }
}
impl ClientOptions {
    #[must_use]
    pub fn tool(route: ConnectionMode) -> Self {
        Self {
            mode: RuntimeMode::Tool,
            route_pin: Some(route),
            ..Self::default()
        }
    }
}

#[path = "client/account_scope.rs"]
mod account_scope;
#[cfg(all(test, feature = "test-support"))]
mod account_scope_tests;

#[path = "client/ibuaa.rs"]
mod ibuaa;
#[path = "client/repository.rs"]
mod repository;
#[cfg(test)]
#[path = "client/shared_rebind_tests.rs"]
mod shared_rebind_tests;

#[cfg(test)]
#[path = "client/paging_tests.rs"]
mod paging_tests;

#[path = "client/spoc_classroom_export.rs"]
mod spoc_classroom_export;

const FOREGROUND_RESUME_RESET_THRESHOLD: Duration = Duration::from_secs(10);

/// 聚合客户端，向宿主提供全部 `&self` 并发安全、纯 `Auto` 软路由的业务入口。
pub struct UbaaClient {
    pub(super) raw_diagnostics: super::RawDiagnostics,
    pub(super) events: Arc<CoreEventBus>,
    pub(super) transport_hub: Arc<TransportHub>,
    pub(super) routing: Arc<RoutingEngine>,
    pub(super) auth_tree: Arc<AuthTree>,
    pub(super) repository: Arc<Repository>,
    pub(super) network: super::ClientNetworkControl,
    pub(super) route_generation: Arc<AtomicU64>,
    pub(super) direct_state: Arc<RouteSessionState>,
    pub(super) webvpn_state: Arc<RouteSessionState>,
    pub(super) sessions: SessionCoordinator,
    pub(super) session_conflict_seen: Arc<AtomicBool>,
    pub(super) interactive: Arc<super::interactive_auth::state::InteractiveAuthController>,
    pub(super) mail: Arc<std::sync::Mutex<super::mail::MailState>>,
    pub(super) bhpan: Arc<std::sync::Mutex<super::bhpan::state::BhpanState>>,
    pub(super) bhpan_token: super::bhpan::state::SharedBhpanToken,
    pub(super) cloud_print: Arc<std::sync::Mutex<Option<Box<ClientRuntime>>>>,
    pub(super) cloud_print_login: Arc<tokio::sync::Mutex<()>>,
    pub(super) verified_login: RwLock<Option<(String, uuid::Uuid, bool, std::time::Instant)>>,
    pub(super) verified_login_generations: RwLock<Option<(uuid::Uuid, uuid::Uuid)>>,
    pub(super) consumer_closed: CancellationToken,
}

impl UbaaClient {
    /// 返回当前客户端的安全请求诊断收集器。
    #[must_use]
    pub fn raw_diagnostics(&self) -> super::RawDiagnostics {
        self.raw_diagnostics.clone()
    }

    /// 返回不持有业务锁的网络观察入口。
    #[must_use]
    pub fn network_control(&self) -> super::ClientNetworkControl {
        self.network
    }

    /// 返回当前正在等待宿主回填密码的 L0b 请求编号列表，供事件流迟到挂载时补发。
    #[must_use]
    pub fn pending_l0b_requests(&self) -> Vec<u64> {
        self.auth_tree.pending_l0b_request_ids()
    }

    /// 若客户端在事件流挂载前已进入 L0 冷却，返回触发原因供迟到订阅补发 `AuthNeedsInteraction`。
    #[must_use]
    pub fn l0_cooldown_reason(&self) -> Option<String> {
        self.auth_tree.l0_cooldown_reason()
    }

    /// 允许 GUI 在订阅前进入 L0b，稍后从挂起请求恢复投递。
    pub fn enable_interactive_l0b(&self) {
        self.auth_tree.enable_interactive_l0b();
    }

    /// 订阅 Core 单向事件流（`RequestL0bCredential` / `AuthNeedsInteraction` / `ResourceUpdated` / `SessionChanged`）。
    #[must_use]
    pub fn subscribe_events(&self) -> CoreEventReceiver {
        self.events.subscribe()
    }

    /// 宿主响应 `CoreEvent::RequestL0bCredential` 回填密码；密码在 SSO POST 后立刻清零，不落盘。
    #[must_use]
    pub fn supply_l0b_credential(&self, request_id: u64, password: Zeroizing<String>) -> bool {
        self.auth_tree.supply_l0b_credential(request_id, password)
    }

    /// 宿主明确拒绝提供 L0b 凭据时调用，立即释放 L0 锁并广播 `AuthNeedsInteraction`。
    #[must_use]
    pub fn decline_l0b_credential(&self, request_id: u64) -> bool {
        self.auth_tree.decline_l0b_credential(request_id)
    }

    /// 宿主暂时无法读取安全存储，允许冷却结束后重新请求凭据。
    #[must_use]
    pub fn decline_l0b_credential_transient(&self, request_id: u64) -> bool {
        self.auth_tree.decline_l0b_credential_transient(request_id)
    }

    /// 手动重试前回收旧连接并解除短期冷却，保留路线选择和认证代次。
    pub fn prepare_manual_retry(&self) {
        self.transport_hub.reset_connections();
        self.auth_tree.clear_transient_cooldown();
    }

    /// 换网时清除域名偏好、回收旧连接并在后台重新探测网关，
    /// 绝不取消健康的在途请求。
    pub fn on_network_changed(&self) {
        self.prepare_manual_retry();
        self.routing.on_network_changed();
    }

    /// 恢复前台时，换网或后台停留满十秒才重置连接并重新探测网关。
    pub fn on_foreground_resumed(&self, background_duration: Duration, network_changed: bool) {
        if network_changed {
            self.on_network_changed();
        } else if background_duration >= FOREGROUND_RESUME_RESET_THRESHOLD {
            self.prepare_manual_retry();
            self.routing.probe_in_background();
        }
    }

    /// 撤销依赖原路由的准备结果，重置路由状态并立即重新探测校园网关。
    pub async fn reset_network_routing(&self) -> NetworkState {
        self.route_generation.fetch_add(1, Ordering::AcqRel);
        self.prepare_manual_retry();
        self.routing.reset().await
    }

    /// 返回只关闭当前客户端的独立控制句柄。
    #[must_use]
    pub fn close_control(&self) -> super::ClientCloseControl {
        super::ClientCloseControl(self.consumer_closed.clone())
    }

    /// 返回当前客户端绑定的进程内账号栅栏。
    #[must_use]
    pub fn account_fence(&self) -> Option<super::AccountFence> {
        self.repository
            .account_fence
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    /// 将当前客户端绑定到宿主管理的进程内账号代次（`&self`）。
    pub fn bind_account_fence(&self, guard: Option<super::AccountFence>) {
        self.bind_account_fence_with_diagnostics(guard, None);
    }

    /// 同时传入诊断所需的账号名。首次绑定时可保留该账号已核验的原生会话（`&self`）。
    pub fn bind_account_fence_with_diagnostics(
        &self,
        guard: Option<super::AccountFence>,
        username: Option<String>,
    ) {
        let mut mail = self.mail_state();
        let current = self.account_fence();
        let guard = guard.map(|guard| {
            if username.is_none() && guard.account_identity().is_some() {
                return guard;
            }
            let identity = username.as_deref().or_else(|| {
                current
                    .as_ref()
                    .filter(|current| current.same_scope(&guard))?
                    .account_identity()
            });
            guard.with_account_identity(identity)
        });
        let changed = match (&current, &guard) {
            (Some(current), Some(next)) => {
                !current.same_account(next)
                    || (!current.same_scope(next) && self.is_session_conflicted())
            }
            _ => true,
        };
        let mut retention_conflict = false;
        if let Some(next) = &guard
            && !next.retains_session()
            && current
                .as_ref()
                .is_none_or(super::AccountFence::retains_session)
            && let Err(error) = next
                .with_current(|| self.sessions.stop_retaining())
                .and_then(std::convert::identity)
        {
            // 本次退出发现的冲突必须留给注销流程处理，不能在解绑时抹掉。
            retention_conflict = self.sessions.is_conflicted();
            tracing::warn!(code=?error.code,"无法撤销本机持久会话材料");
        }
        if changed {
            mail.reset();
            self.reset_campus_preference();
            let adopting_account = username
                .as_deref()
                .filter(|_| current.is_none() && guard.is_some());
            if current.is_some() || guard.is_none() || self.is_session_conflicted() {
                if !retention_conflict {
                    match self
                        .sessions
                        .detach()
                        .and_then(|()| self.sync_session_revisions())
                    {
                        Ok(()) => self.session_conflict_seen.store(false, Ordering::Release),
                        Err(error) => tracing::warn!(code=?error.code,"原账号会话已失效"),
                    }
                }
                self.unbind_repository();
                self.direct_state.clear_memory();
                self.webvpn_state.clear_memory();
                self.auth_tree.clear_all();
            } else {
                self.auth_tree.clear_l0_cooldown();
                self.repository.clear_memory();
                self.direct_state.reset_msa();
                self.webvpn_state.reset_msa();
            }
            self.auth_tree.ibuaa.reset_scope(adopting_account);
            self.bhpan_token.clear();
            *self
                .bhpan
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) =
                super::bhpan::state::BhpanState::default();
            *self
                .verified_login
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            *self
                .verified_login_generations
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            *self
                .cloud_print
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        }
        let diagnostic_username = guard
            .as_ref()
            .and_then(super::AccountFence::account_identity)
            .map(str::to_owned);
        self.raw_diagnostics
            .bind_account_fence(guard.clone(), diagnostic_username);
        *self
            .repository
            .account_fence
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = guard;
        drop(mail);
        if let Some(name) = username {
            self.remember_account_username(&name);
        }
    }

    /// 使用内存会话打开登录前的前台客户端。
    /// # Errors
    /// 客户端初始化失败时返回错误。
    pub fn open(_config_dir: impl AsRef<Path>) -> Result<Self> {
        Self::open_with_options(ClientOptions::default())
    }
    /// 返回当前客户端的本地会话是否已因外部变更而冲突失效。
    #[must_use]
    pub fn is_session_conflicted(&self) -> bool {
        self.sessions.is_conflicted() || self.session_conflict_seen.load(Ordering::Acquire)
    }
    /// 检查当前客户端的本地会话是否仍与底层会话存储版本一致。
    #[must_use]
    pub fn is_session_current(&self) -> bool {
        !self.is_session_conflicted() && self.sessions.is_current()
    }
    /// # Errors
    /// 无法加载会话或初始化路线时失败。
    pub fn open_with_options(options: ClientOptions) -> Result<Self> {
        let probe = CachingGatewayProbe::with_default_ttl(
            Box::new(SystemGatewayProbe) as Box<dyn GatewayProbe>
        );
        Self::build(
            ReqwestTransport::new(),
            ReqwestTransport::new(),
            probe,
            super::RawDiagnostics::default(),
            options,
        )
        .map_err(|error| error.with_initialization_failure(InitializationFailure::Session))
    }
    /// # Errors
    /// 仅允许有效前台账号接管已确认的内存登录。
    pub fn activate_account(&self, store: EncryptedFileSessionStore) -> Result<()> {
        if self.direct_state.runtime_mode != RuntimeMode::Foreground {
            return Err(crate::error::UbaaError::invalid_input(
                "当前模式不允许持久化会话",
            ));
        }
        let _direct = self
            .direct_state
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let _vpn = self
            .webvpn_state
            .session_store_lock
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(fence) = self.account_fence() {
            fence.check()?;
            if !fence.retains_session() {
                return Ok(());
            }
        }
        self.sessions.activate_account(store)?;
        self.sync_session_revisions()
    }

    pub(super) fn sync_session_revisions(&self) -> Result<()> {
        for route in [&self.direct_state, &self.webvpn_state] {
            route.set_session_revision(route.store.load_versioned()?.0);
        }
        Ok(())
    }

    /// 使用可注入传输和文件会话存储构造客户端，默认采用 `Auto` 策略和系统网关探测。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn with_transports<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: impl SessionStore + 'static,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            CachingGatewayProbe::with_default_ttl(
                Box::new(SystemGatewayProbe) as Box<dyn GatewayProbe>
            ),
            (super::RawDiagnostics::default(), None, None),
        )
    }

    /// 使用可注入传输和路由输入构造聚合客户端。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(any(test, feature = "test-support"))]
    #[doc(hidden)]
    pub fn with_routing<TDirect, TWebVpn, P>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: impl SessionStore + 'static,
        route_pin: Option<ConnectionMode>,
        probe: P,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
        P: GatewayProbe + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            CachingGatewayProbe::with_default_ttl(Box::new(probe) as Box<dyn GatewayProbe>),
            (super::RawDiagnostics::default(), route_pin, None),
        )
    }

    /// 使用可注入传输、路由输入与探测缓存 TTL 构造测试客户端。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    pub fn with_routing_and_probe_ttl<TDirect, TWebVpn, P>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: impl SessionStore + 'static,
        route_pin: Option<ConnectionMode>,
        probe: P,
        probe_ttl: Duration,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
        P: GatewayProbe + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            CachingGatewayProbe::new(Box::new(probe) as Box<dyn GatewayProbe>, probe_ttl),
            (super::RawDiagnostics::default(), route_pin, None),
        )
    }

    #[cfg(any(test, feature = "test-support"))]
    pub(crate) fn build_with_probe<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: impl SessionStore + 'static,
        probe: CachingGatewayProbe<Box<dyn GatewayProbe>>,
        extras: (
            super::RawDiagnostics,
            Option<ConnectionMode>,
            Option<std::path::PathBuf>,
        ),
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        let (diagnostics, route_pin, config_dir) = extras;
        Self::build(
            direct_transport,
            webvpn_transport,
            probe,
            diagnostics,
            ClientOptions {
                sessions: Arc::new(store),
                enable_ibuaa: config_dir.is_some(),
                route_pin,
                ..ClientOptions::default()
            },
        )
    }

    /// 在合成网络中运行完整的客户端配置。
    /// # Errors
    /// 存储不可用时失败。
    #[cfg(any(test, feature = "test-support"))]
    #[doc(hidden)]
    pub fn with_test_options(
        direct: impl HttpTransport + 'static,
        webvpn: impl HttpTransport + 'static,
        probe: impl GatewayProbe + 'static,
        options: ClientOptions,
    ) -> Result<Self> {
        Self::build(
            direct,
            webvpn,
            CachingGatewayProbe::with_default_ttl(Box::new(probe) as Box<dyn GatewayProbe>),
            super::RawDiagnostics::default(),
            options,
        )
    }

    fn build(
        direct_transport: impl HttpTransport + 'static,
        webvpn_transport: impl HttpTransport + 'static,
        probe: CachingGatewayProbe<Box<dyn GatewayProbe>>,
        diagnostics: super::RawDiagnostics,
        options: ClientOptions,
    ) -> Result<Self> {
        let ClientOptions {
            mode,
            sessions,
            route_pin,
            mut enable_ibuaa,
            credentials,
            app_service,
        } = options;
        if mode == RuntimeMode::BackgroundIsolated {
            if !sessions.allows_background_isolated() {
                return Err(crate::error::UbaaError::invalid_input(
                    "后台隔离模式不允许使用前台会话存储",
                ));
            }
            enable_ibuaa = false;
        }
        let sessions = SessionCoordinator::new(sessions)?;
        let probe = Arc::new(probe);
        let events = Arc::new(CoreEventBus::new());
        let direct_http: Arc<dyn HttpTransport> =
            Arc::new(crate::ports::diagnostics::RecordingTransport {
                inner: direct_transport,
                diagnostics: diagnostics.clone(),
                route: ConnectionMode::Direct,
            });
        let webvpn_http: Arc<dyn HttpTransport> =
            Arc::new(crate::ports::diagnostics::RecordingTransport {
                inner: webvpn_transport,
                diagnostics: diagnostics.clone(),
                route: ConnectionMode::WebVpn,
            });
        let transport_hub = Arc::new(TransportHub::from_transports(
            direct_http,
            webvpn_http,
            Arc::new(ReqwestTransport::for_ibuaa()),
        ));
        let ibuaa = Arc::new(if enable_ibuaa {
            IbuaaCoordinator::new(Arc::clone(transport_hub.ibuaa_http()), sessions.clone())
        } else {
            IbuaaCoordinator::disabled()
        });
        let mut auth_tree = AuthTree::new(Arc::clone(&events), ibuaa);
        auth_tree.credentials = credentials;
        let auth_tree = Arc::new(auth_tree);
        let repository = Repository::new(Arc::clone(&events));

        let routing = Arc::new(RoutingEngine::production_with_probe(
            Arc::clone(&probe),
            route_pin,
        ));

        let shared_closed = CancellationToken::new();
        let mut direct_state = build_route_state(
            ConnectionMode::Direct,
            &sessions,
            &transport_hub,
            &diagnostics,
            &shared_closed,
            mode,
            app_service.clone(),
        )?;
        let mut webvpn_state = build_route_state(
            ConnectionMode::WebVpn,
            &sessions,
            &transport_hub,
            &diagnostics,
            &shared_closed,
            mode,
            app_service.clone(),
        )?;

        direct_state.account_fence = Arc::clone(&repository.account_fence);
        webvpn_state.account_fence = Arc::clone(&repository.account_fence);

        let network = super::ClientNetworkControl;
        let (direct_state, webvpn_state) = RouteSessionState::pair(direct_state, webvpn_state);
        Ok(Self {
            raw_diagnostics: diagnostics,
            events,
            transport_hub,
            routing,
            auth_tree,
            repository: Arc::new(repository),
            network,
            route_generation: Arc::new(AtomicU64::new(0)),
            direct_state,
            webvpn_state,
            sessions,
            session_conflict_seen: Arc::new(AtomicBool::new(false)),
            interactive: Arc::new(
                super::interactive_auth::state::InteractiveAuthController::default(),
            ),
            mail: Arc::default(),
            bhpan: Arc::new(std::sync::Mutex::new(
                super::bhpan::state::BhpanState::default(),
            )),
            bhpan_token: super::bhpan::state::SharedBhpanToken::default(),
            cloud_print: Arc::default(),
            cloud_print_login: Arc::default(),
            verified_login: RwLock::new(None),
            verified_login_generations: RwLock::new(None),
            consumer_closed: shared_closed,
        })
    }

    /// 打开一个栈上请求执行视图（零锁，供任意 `&self` 并发调用使用）。
    #[must_use]
    pub(crate) fn open_call(&self, route: ConnectionMode, use_fast_connect: bool) -> ClientRuntime {
        let state = Arc::clone(self.state_for(route));
        let ctx = RequestContext::for_read(use_fast_connect);
        ClientRuntime::from_route_state(state, ctx)
    }

    #[must_use]
    pub(crate) fn state_for(&self, route: ConnectionMode) -> &Arc<RouteSessionState> {
        match route {
            ConnectionMode::Direct => &self.direct_state,
            ConnectionMode::WebVpn => &self.webvpn_state,
        }
    }

    #[must_use]
    pub(crate) fn runtime_for(&self, route: ConnectionMode) -> ClientRuntime {
        self.open_call(route, false)
    }

    /// 返回当前存在活动会话的路线列表。
    #[must_use]
    pub fn active_routes(&self) -> Vec<ConnectionMode> {
        let mut active = Vec::new();
        if self.direct_state.has_local_session() {
            active.push(ConnectionMode::Direct);
        }
        if self.webvpn_state.has_local_session() {
            active.push(ConnectionMode::WebVpn);
        }
        active
    }

    /// 返回当前客户端使用的默认路由策略（生产恒为 `RoutePolicy::Auto`，除非显式固定路线）。
    #[must_use]
    pub fn default_route_policy(&self) -> RoutePolicy {
        self.routing.default_policy()
    }
}

fn build_route_state(
    mode: ConnectionMode,
    sessions: &SessionCoordinator,
    transport_hub: &Arc<TransportHub>,
    diagnostics: &super::RawDiagnostics,
    shared_closed: &CancellationToken,
    runtime_mode: RuntimeMode,
    app_service: Option<ClientAppService>,
) -> Result<RouteSessionState> {
    let store = sessions.route_store(mode);
    let mut state = RouteSessionState::from_versioned(
        mode,
        Arc::clone(transport_hub),
        store,
        Arc::new(SystemTime::now),
    )?;
    state.diagnostics = diagnostics.clone();
    *state
        .consumer_closed
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner) = shared_closed.clone();
    state.runtime_mode = runtime_mode;
    state.app_service = RwLock::new(app_service);
    Ok(state)
}

#[cfg(test)]
#[test]
fn 手动重试保留域名回退记录而换网立即清除() {
    use crate::facade::testing::{PanicTransport, TestProbe};
    use crate::routing::domains::RouteTarget;
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        MemorySessionStore::default(),
        None,
        TestProbe::Fixed(NetworkState::Unknown),
    )
    .unwrap();
    let generation = client.route_generation.load(Ordering::Acquire);
    let target = RouteTarget::Feature(crate::domain::ReadonlyFeature::Spoc);
    client.routing.record_webvpn_fallback("spoc.buaa.edu.cn");
    client.prepare_manual_retry();
    assert_eq!(client.route_generation.load(Ordering::Acquire), generation);
    let route = client.routing.select_initial_route_sync(target);
    assert_eq!(route.mode, ConnectionMode::WebVpn);
    assert!(route.diagnostic.used_fallback);
    client.on_network_changed();
    assert_eq!(
        client.routing.select_initial_route_sync(target).mode,
        ConnectionMode::Direct
    );
}

#[cfg(test)]
#[tokio::test]
async fn 首次绑定账号时清除绑定前的自动登录冷却() {
    use crate::facade::testing::{PanicTransport, TestProbe};
    use futures_util::FutureExt;
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        MemorySessionStore::default(),
        None,
        TestProbe::Fixed(NetworkState::Unknown),
    )
    .unwrap();
    client.enable_interactive_l0b();
    client.remember_account_username("fixture-user");
    let mut rt = client.runtime_for(ConnectionMode::Direct);
    let mut pending = Box::pin(client.auth_tree.ensure_l1_reauth(&mut rt, 0));
    assert!(pending.as_mut().now_or_never().is_none());
    assert!(client.decline_l0b_credential(client.auth_tree.pending_l0b_request_ids()[0]));
    assert!(pending.await.is_err());
    assert_eq!(client.l0_cooldown_reason().as_deref(), Some("l0b_declined"));
    client.bind_account_fence_with_diagnostics(
        Some(super::AccountFence::new(1)),
        Some("fixture-user".into()),
    );
    assert!(client.l0_cooldown_reason().is_none());
}
