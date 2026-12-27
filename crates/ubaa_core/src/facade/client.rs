//! `UbaaClient` 全 `&self` 并发门面入口。

use std::path::{Path, PathBuf};
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, AtomicU64, Ordering},
};
use std::time::{Duration, SystemTime};

use zeroize::Zeroizing;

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
use crate::session::{DualSessionCoordinator, FileSessionStore};
use crate::transport::{CancellationToken, RequestContext, TransportHub};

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
    pub(super) config_dir: Option<PathBuf>,
    pub(super) route_generation: Arc<AtomicU64>,
    pub(super) direct_state: Arc<RouteSessionState>,
    pub(super) webvpn_state: Arc<RouteSessionState>,
    pub(super) sessions: DualSessionCoordinator,
    pub(super) session_conflict_seen: Arc<AtomicBool>,
    pub(super) business_sessions: Arc<crate::session::business_cache::BusinessSessionCache>,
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
            (Some(current), Some(next)) => !current.same_account(next),
            _ => true,
        };
        if changed {
            mail.reset();
            self.reset_campus_preference();
            let adopting_account = username
                .as_deref()
                .filter(|_| current.is_none() && guard.is_some());
            if current.is_some() {
                self.repository.unbind_sqlite();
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
        if !changed
            && let (Some(previous), Some(next)) = (&current, &guard)
            && previous.retains_session()
            && !next.retains_session()
            && let Err(error) = next
                .with_current(|| {
                    self.clear_business_session_cache();
                    self.auth_tree.ibuaa.discard_ticket_binding()
                })
                .and_then(std::convert::identity)
        {
            tracing::warn!(code = ?error.code, "无法撤销本机持久会话材料");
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

    /// 使用纯 `Auto` 软路由与配置目录构造客户端；绝不读取或保存 `domain_routes.json`。
    ///
    /// # Errors
    /// 配置目录不可用或双路线会话损坏时返回稳定初始化失败原因。
    pub fn open(config_dir: impl AsRef<Path>) -> Result<Self> {
        Self::open_with_route_pin(config_dir, None)
    }

    /// 供 `core_live` / `bhpan_publish` 显式固定路线打开客户端；App 宿主应使用 [`Self::open`]。
    ///
    /// # Errors
    /// 配置目录不可用或双路线会话损坏时返回稳定初始化失败原因。
    pub fn open_with_route_pin(
        config_dir: impl AsRef<Path>,
        route_pin: Option<ConnectionMode>,
    ) -> Result<Self> {
        Self::open_with_diagnostics(
            config_dir.as_ref(),
            super::RawDiagnostics::default(),
            route_pin,
        )
    }

    fn open_with_diagnostics(
        config_dir: &Path,
        diagnostics: super::RawDiagnostics,
        route_pin: Option<ConnectionMode>,
    ) -> Result<Self> {
        let probe = CachingGatewayProbe::with_default_ttl(
            Box::new(SystemGatewayProbe) as Box<dyn GatewayProbe>
        );
        Self::build_with_probe(
            ReqwestTransport::new(),
            ReqwestTransport::new(),
            FileSessionStore::new(config_dir).map_err(|error| {
                error.with_initialization_failure(InitializationFailure::Session)
            })?,
            probe,
            (diagnostics, route_pin, Some(config_dir.to_path_buf())),
        )
        .map_err(|error| error.with_initialization_failure(InitializationFailure::Session))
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
        store: FileSessionStore,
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
        store: FileSessionStore,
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
        store: FileSessionStore,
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

    pub(crate) fn build_with_probe<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: FileSessionStore,
        probe: CachingGatewayProbe<Box<dyn GatewayProbe>>,
        extras: (
            super::RawDiagnostics,
            Option<ConnectionMode>,
            Option<PathBuf>,
        ),
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        let (diagnostics, route_pin, config_dir) = extras;
        let business_sessions = Arc::new(
            crate::session::business_cache::BusinessSessionCache::new(&store),
        );
        let sessions = DualSessionCoordinator::new(store)?.with_business_cache(&business_sessions);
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
        let ibuaa = Arc::new(match config_dir.as_deref() {
            Some(dir) => IbuaaCoordinator::new(Arc::clone(transport_hub.ibuaa_http()), dir),
            None => IbuaaCoordinator::disabled(),
        });
        let auth_tree = Arc::new(AuthTree::new(Arc::clone(&events), Arc::clone(&ibuaa)));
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
            &business_sessions,
        )?;
        let mut webvpn_state = build_route_state(
            ConnectionMode::WebVpn,
            &sessions,
            &transport_hub,
            &diagnostics,
            &shared_closed,
            &business_sessions,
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
            config_dir,
            route_generation: Arc::new(AtomicU64::new(0)),
            direct_state,
            webvpn_state,
            sessions,
            session_conflict_seen: Arc::new(AtomicBool::new(false)),
            business_sessions,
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
    sessions: &DualSessionCoordinator,
    transport_hub: &Arc<TransportHub>,
    diagnostics: &super::RawDiagnostics,
    shared_closed: &CancellationToken,
    business_sessions: &Arc<crate::session::business_cache::BusinessSessionCache>,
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
    *state
        .business_sessions
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(Arc::clone(business_sessions));
    Ok(state)
}

#[cfg(test)]
#[test]
fn 手动重试保留域名回退记录而换网立即清除() {
    use crate::facade::testing::{PanicTransport, TestProbe};
    use crate::routing::domains::RouteTarget;
    let root = ubaa_test_support::test_temp_dir("manual_retry").unwrap();
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        FileSessionStore::new(&root).unwrap(),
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
    let root = ubaa_test_support::test_temp_dir("initial_bind_cooldown").unwrap();
    let client = UbaaClient::with_routing(
        PanicTransport,
        PanicTransport,
        FileSessionStore::new(&root).unwrap(),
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
