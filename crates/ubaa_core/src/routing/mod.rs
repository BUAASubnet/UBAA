//! Pure `Auto` 软路由引擎、`RouteHint`、校园网拦截页判定与换网探针。

pub(crate) mod domains;

use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::time::Duration;

use async_trait::async_trait;

use crate::connection::{
    CachingGatewayProbe, GatewayProbe, NetworkState, RouteDiagnostic, RouteResolution,
};
use crate::domain::{ConnectionMode, RoutePolicy};
use crate::error::UbaaError;
use crate::time::RealTimestamp;

use self::domains::{DomainRoutes, RouteTarget, is_direct_only_target, off_campus_prefers_webvpn};

tokio::task_local! { static READ_ROUTE: ConnectionMode; }

pub async fn with_read_route<T>(route: ConnectionMode, read: impl Future<Output = T>) -> T {
    READ_ROUTE.scope(route, read).await
}

const GATEWAY_PROBE_BUDGET: Duration = Duration::from_millis(500);
const CAMPUS_BLOCK_BODY_LIMIT: usize = 1024;
const CAMPUS_BLOCK_HTML: &str = "<html><body><h1>请在校园网环境下访问</h1></body></html>";

/// 进程内全局软路由提示，仅使用无锁原子状态。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u8)]
pub(crate) enum RouteHintState {
    PreferDirect = 0,
    PreferWebVpn = 1,
}

pub(crate) struct RouteHint {
    raw: AtomicU8,
}

impl Default for RouteHint {
    fn default() -> Self {
        Self::new(RouteHintState::PreferDirect)
    }
}

impl RouteHint {
    #[must_use]
    pub(crate) const fn new(initial: RouteHintState) -> Self {
        Self {
            raw: AtomicU8::new(initial as u8),
        }
    }

    #[must_use]
    pub(crate) fn get(&self) -> RouteHintState {
        match self.raw.load(Ordering::Acquire) {
            1 => RouteHintState::PreferWebVpn,
            _ => RouteHintState::PreferDirect,
        }
    }

    pub(crate) fn set(&self, state: RouteHintState) {
        self.raw.store(state as u8, Ordering::Release);
    }
}

/// 异步网关探针擦除接口，便于 `RoutingEngine` 在生产与测试间共享实现。
#[async_trait]
pub(crate) trait AsyncGatewayProbe: Send + Sync {
    async fn probe_async(&self, budget: Duration) -> NetworkState;
    fn invalidate(&self);
    fn probe_sync(&self, budget: Duration) -> NetworkState;
}

#[async_trait]
impl<P: GatewayProbe + 'static> AsyncGatewayProbe for Arc<CachingGatewayProbe<P>> {
    async fn probe_async(&self, budget: Duration) -> NetworkState {
        CachingGatewayProbe::probe_async(self, budget).await
    }

    fn invalidate(&self) {
        CachingGatewayProbe::invalidate(self);
    }

    fn probe_sync(&self, budget: Duration) -> NetworkState {
        self.probe(budget)
    }
}

/// 软路由初始选择结果。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct RouteSelection {
    pub(crate) target: RouteTarget,
    pub(crate) resolution: RouteResolution,
    pub(crate) use_fast_connect: bool,
    pub(crate) allow_webvpn_fallback: bool,
}

struct SyncRefreshGuard {
    routing: Arc<RoutingEngine>,
    active: bool,
}

impl Drop for SyncRefreshGuard {
    fn drop(&mut self) {
        if self.active {
            self.routing
                .sync_refresh_running
                .store(false, Ordering::SeqCst);
        }
    }
}

/// 中心化纯 `Auto` 软路由引擎（可选内部 `route_pin` 仅服务于诊断 CLI）。
pub(crate) struct RoutingEngine {
    hint: RouteHint,
    domain_routes: DomainRoutes,
    probe: Arc<dyn AsyncGatewayProbe>,
    route_pin: std::sync::RwLock<Option<ConnectionMode>>,
    sync_refresh_running: AtomicBool,
    sync_refresh_dirty: AtomicBool,
}

impl RoutingEngine {
    #[must_use]
    pub(crate) fn production_with_probe<P: GatewayProbe + 'static>(
        probe: Arc<CachingGatewayProbe<P>>,
        route_pin: Option<ConnectionMode>,
    ) -> Self {
        Self {
            hint: RouteHint::default(),
            domain_routes: DomainRoutes::new(),
            probe: Arc::new(probe),
            route_pin: std::sync::RwLock::new(route_pin),
            sync_refresh_running: AtomicBool::new(false),
            sync_refresh_dirty: AtomicBool::new(false),
        }
    }

    #[must_use]
    pub(crate) fn route_pin(&self) -> Option<ConnectionMode> {
        *self
            .route_pin
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    #[cfg(any(test, feature = "test-support"))]
    pub(crate) fn set_route_pin(&self, pin: Option<ConnectionMode>) {
        *self
            .route_pin
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = pin;
    }

    /// 显式刷新（如 `userRefreshing`）在探测到回到校园网时立刻切回 `PreferDirect` 并清空域名记忆。
    pub(crate) async fn probe_for_user_refresh(&self) -> NetworkState {
        self.probe.invalidate();
        let state = self.probe.probe_async(GATEWAY_PROBE_BUDGET).await;
        self.apply_probe_outcome(state);
        state
    }

    pub(crate) fn on_network_changed(self: &Arc<Self>) {
        self.domain_routes.clear();
        self.probe_in_background();
    }

    /// 失效旧探测结果，后台刷新软路由。
    pub(crate) fn probe_in_background(self: &Arc<Self>) {
        self.probe.invalidate();
        let routing = Arc::clone(self);
        if let Ok(handle) = tokio::runtime::Handle::try_current() {
            handle.spawn(async move {
                let state = routing.probe.probe_async(GATEWAY_PROBE_BUDGET).await;
                routing.apply_probe_outcome(state);
            });
        } else {
            // 同步宿主入口可能运行在 Tokio 之外：按实例合并连发换网事件，既不无限建线程也不伪造 OffCampus。
            routing.sync_refresh_dirty.store(true, Ordering::SeqCst);
            if routing
                .sync_refresh_running
                .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
                .is_err()
            {
                return;
            }
            let guard = SyncRefreshGuard {
                routing: Arc::clone(&routing),
                active: true,
            };
            let _ = std::thread::Builder::new()
                .name("ubaa-route-refresh".into())
                .spawn(move || {
                    let mut guard = guard;
                    loop {
                        routing.sync_refresh_dirty.store(false, Ordering::SeqCst);
                        let state = routing.probe.probe_sync(GATEWAY_PROBE_BUDGET);
                        routing.apply_probe_outcome(state);
                        if !routing.sync_refresh_dirty.load(Ordering::SeqCst) {
                            guard.active = false;
                            routing.sync_refresh_running.store(false, Ordering::SeqCst);
                            if routing.sync_refresh_dirty.load(Ordering::SeqCst)
                                && routing
                                    .sync_refresh_running
                                    .compare_exchange(
                                        false,
                                        true,
                                        Ordering::SeqCst,
                                        Ordering::SeqCst,
                                    )
                                    .is_ok()
                            {
                                guard.active = true;
                                continue;
                            }
                            break;
                        }
                    }
                });
        }
    }

    /// 重置全部网络路由状态并重新探测网关。
    pub(crate) async fn reset(&self) -> NetworkState {
        self.domain_routes.clear();
        self.hint.set(RouteHintState::PreferDirect);
        self.probe.invalidate();
        let state = self.probe.probe_async(GATEWAY_PROBE_BUDGET).await;
        self.apply_probe_outcome(state);
        state
    }

    fn apply_probe_outcome(&self, state: NetworkState) {
        match state {
            NetworkState::Campus => {
                self.hint.set(RouteHintState::PreferDirect);
                self.domain_routes.clear();
            }
            NetworkState::OffCampus => {
                self.hint.set(RouteHintState::PreferWebVpn);
            }
            NetworkState::Unknown => {}
        }
    }

    /// 解析单次请求的初始路线、是否启用 1.5s 快速建连、以及是否允许原语级 `WebVPN` 兜底。
    pub(crate) async fn select_initial_route(
        &self,
        target: RouteTarget,
        for_recovery: bool,
    ) -> RouteSelection {
        if let Some(pinned) = self.pinned_selection(target) {
            return pinned;
        }

        if is_direct_only_target(target) {
            return self.auto_selection(target, NetworkState::Unknown, for_recovery);
        }

        let network = if for_recovery {
            self.probe_for_user_refresh().await
        } else {
            let state = self.probe.probe_async(GATEWAY_PROBE_BUDGET).await;
            self.apply_probe_outcome(state);
            state
        };

        self.auto_selection(target, network, for_recovery)
    }

    pub(crate) fn select_initial_route_sync(&self, target: RouteTarget) -> RouteResolution {
        if let Some(pinned) = self.pinned_selection(target) {
            return pinned.resolution;
        }
        let network = if is_direct_only_target(target) {
            NetworkState::Unknown
        } else {
            self.probe.probe_sync(GATEWAY_PROBE_BUDGET)
        };
        if network == NetworkState::Campus {
            self.apply_probe_outcome(network);
        }
        self.auto_selection(target, network, false).resolution
    }

    #[cfg(any(test, feature = "test-support"))]
    pub(crate) fn invalidate_probe(&self) {
        self.probe.invalidate();
    }

    pub(crate) fn default_policy(&self) -> RoutePolicy {
        self.pinned_selection(RouteTarget::Authentication)
            .map_or(RoutePolicy::Auto, |selection| selection.resolution.policy)
    }

    fn auto_selection(
        &self,
        target: RouteTarget,
        network: NetworkState,
        for_recovery: bool,
    ) -> RouteSelection {
        let direct_only = is_direct_only_target(target);
        let now = RealTimestamp::now();
        let remembered = !direct_only
            && network != NetworkState::Campus
            && self.domain_routes.prefers_webvpn(target, now, for_recovery);
        let prefer_webvpn_by_hint = network == NetworkState::Unknown
            && self.hint.get() == RouteHintState::PreferWebVpn
            && off_campus_prefers_webvpn(target);
        let initial_mode = if direct_only || network == NetworkState::Campus {
            ConnectionMode::Direct
        } else if prefer_webvpn_by_hint
            || remembered
            || (network == NetworkState::OffCampus && off_campus_prefers_webvpn(target))
        {
            ConnectionMode::WebVpn
        } else {
            ConnectionMode::Direct
        };

        let use_fast_connect = !direct_only
            && initial_mode == ConnectionMode::Direct
            && network != NetworkState::Campus;
        RouteSelection {
            target,
            resolution: RouteResolution {
                switched_fallback: false,
                auth_recovered: false,
                mode: initial_mode,
                policy: RoutePolicy::Auto,
                diagnostic: RouteDiagnostic {
                    used_fallback: remembered,
                    ..RouteDiagnostic::new(network, initial_mode)
                },
            },
            use_fast_connect,
            allow_webvpn_fallback: !direct_only && initial_mode == ConnectionMode::Direct,
        }
    }

    pub(crate) fn forget_target(&self, target: RouteTarget) {
        self.domain_routes.forget_target(target);
    }

    pub(crate) fn observe_webvpn_recovery(
        &self,
        fallback_domain: Option<&str>,
        confirmed: bool,
        forget_failure: bool,
        obs: &crate::transport::context::TaskNetworkObservation,
    ) {
        if confirmed {
            if let Some(domain) = fallback_domain
                && obs.failure_domain.as_deref() != Some(domain)
            {
                self.record_webvpn_fallback(domain);
            }
        } else if forget_failure && let Some(domain) = &obs.failure_domain {
            self.domain_routes.forget(domain);
        }
    }

    /// 缺失 `WebVPN` 会话时只为显式会话恢复保留目标。普通读写仍从原路线开始。
    pub(crate) fn record_webvpn_recovery_needed(&self, domain: &str) {
        self.domain_routes
            .remember(domain, RealTimestamp::now(), false);
    }

    pub(crate) fn record_webvpn_fallback(&self, domain: &str) {
        self.domain_routes
            .remember(domain, RealTimestamp::now(), true);
    }
}

/// 严格判断响应是否为明确的 69 字节校园网环境拦截页。
#[must_use]
pub(crate) fn is_campus_network_page(status: u16, body: &[u8]) -> bool {
    (200..300).contains(&status)
        && body.len() <= CAMPUS_BLOCK_BODY_LIMIT
        && std::str::from_utf8(body).is_ok_and(|html| {
            html.trim_start().starts_with('<')
                && html
                    .chars()
                    .filter(|ch| !ch.is_whitespace())
                    .collect::<String>()
                    .eq_ignore_ascii_case(CAMPUS_BLOCK_HTML)
        })
}

/// 仅在 0 字节连接失败或明确校园网拦截页且非 `DIRECT_ONLY` 时允许切换至 `WebVPN`。
#[must_use]
pub(crate) fn should_fallback_to_webvpn(
    error: &UbaaError,
    direct_only: bool,
    policy: RoutePolicy,
) -> bool {
    if direct_only || policy != RoutePolicy::Auto {
        return false;
    }
    error.is_zero_byte_connect_failure() || error.is_campus_network_required()
}

impl RoutingEngine {
    fn pinned_selection(&self, target: RouteTarget) -> Option<RouteSelection> {
        if let Some(pinned) = READ_ROUTE
            .try_with(|route| *route)
            .ok()
            .or_else(|| self.route_pin())
        {
            let policy = match pinned {
                ConnectionMode::Direct => RoutePolicy::Direct,
                ConnectionMode::WebVpn => RoutePolicy::WebVpn,
            };
            return Some(RouteSelection {
                target,
                resolution: RouteResolution {
                    switched_fallback: false,
                    auth_recovered: false,
                    mode: pinned,
                    policy,
                    diagnostic: RouteDiagnostic::new(NetworkState::Unknown, pinned),
                },
                use_fast_connect: false,
                allow_webvpn_fallback: false,
            });
        }
        let _ = target;
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    #[tokio::test]
    async fn 普通读取探测到校外后未知网络沿用网关偏好() {
        let routing = RoutingEngine::production_with_probe(
            Arc::new(CachingGatewayProbe::new(
                crate::facade::testing::TestProbe::Fixed(NetworkState::OffCampus),
                Duration::from_secs(3),
            )),
            None,
        );
        routing.select_initial_route(RouteTarget::User, false).await;
        let next = routing.auto_selection(RouteTarget::CloudPrint, NetworkState::Unknown, false);
        assert_eq!(next.resolution.mode, ConnectionMode::WebVpn);
    }

    #[test]
    fn grades_remember_only_grade_hosts() {
        let routes = DomainRoutes::new();
        let now = RealTimestamp::now();
        for (host, expected) in [
            ("app.buaa.edu.cn", true),
            ("gsmis.buaa.edu.cn", true),
            ("byxt.buaa.edu.cn", false),
            ("it.buaa.edu.cn", false),
        ] {
            routes.clear();
            routes.remember(host, now, true);
            assert_eq!(
                routes.prefers_webvpn(
                    RouteTarget::Feature(crate::domain::ReadonlyFeature::Grades),
                    now,
                    false
                ),
                expected,
                "{host}"
            );
        }
    }

    #[test]
    fn domain_routes_respect_900s_ttl_and_exclude_direct_only() {
        let routes = DomainRoutes::new();
        let mono = Instant::now();
        let wall = std::time::SystemTime::now();
        let now = RealTimestamp::from_parts(mono, wall);
        let after_sleep =
            |elapsed| RealTimestamp::from_parts(mono + Duration::from_millis(100), wall + elapsed);
        routes.remember("spoc.buaa.edu.cn", now, true);
        assert!(routes.prefers_webvpn(
            RouteTarget::Feature(crate::domain::ReadonlyFeature::Spoc),
            after_sleep(Duration::from_secs(899)),
            false
        ));
        assert!(!routes.prefers_webvpn(
            RouteTarget::Feature(crate::domain::ReadonlyFeature::Spoc),
            after_sleep(Duration::from_mins(15)),
            false
        ));
        routes.remember("bhpan.buaa.edu.cn", now, true);
        assert!(!routes.prefers_webvpn(RouteTarget::Bhpan, now, false));
        assert!(!domains::is_direct_only_domain("print.lib.buaa.edu.cn"));
        assert!(domains::is_direct_only_domain("space.lib.buaa.edu.cn"));
    }

    #[test]
    fn campus_network_block_page_detection_is_strict() {
        assert!(is_campus_network_page(200, CAMPUS_BLOCK_HTML.as_bytes()));
        assert!(!is_campus_network_page(
            200,
            b"<html><body>ok</body></html>"
        ));
        assert!(!is_campus_network_page(500, CAMPUS_BLOCK_HTML.as_bytes()));
    }

    #[test]
    fn background_sync_burst_coalesces_without_poisoning_hint() {
        use std::sync::atomic::AtomicUsize;

        struct BurstProbe {
            entered: (std::sync::Mutex<bool>, std::sync::Condvar),
            release: (std::sync::Mutex<bool>, std::sync::Condvar),
            calls: AtomicUsize,
        }
        impl GatewayProbe for BurstProbe {
            fn probe(&self, _: Duration) -> NetworkState {
                if self.calls.fetch_add(1, Ordering::SeqCst) == 0 {
                    *self.entered.0.lock().unwrap() = true;
                    self.entered.1.notify_all();
                    let guard = self.release.0.lock().unwrap();
                    drop(self.release.1.wait_while(guard, |ready| !*ready).unwrap());
                }
                NetworkState::Campus
            }
        }
        struct ArcProbe(Arc<BurstProbe>);
        impl GatewayProbe for ArcProbe {
            fn probe(&self, budget: Duration) -> NetworkState {
                self.0.probe(budget)
            }
        }

        let inner = Arc::new(BurstProbe {
            entered: (std::sync::Mutex::new(false), std::sync::Condvar::new()),
            release: (std::sync::Mutex::new(false), std::sync::Condvar::new()),
            calls: AtomicUsize::new(0),
        });
        let routing = Arc::new(RoutingEngine::production_with_probe(
            Arc::new(CachingGatewayProbe::new(
                ArcProbe(Arc::clone(&inner)),
                Duration::from_secs(3),
            )),
            None,
        ));
        routing.probe_in_background();
        {
            let guard = inner.entered.0.lock().unwrap();
            drop(inner.entered.1.wait_while(guard, |seen| !*seen).unwrap());
        }
        for _ in 0..5 {
            routing.probe_in_background();
        }
        assert_eq!(routing.hint.get(), RouteHintState::PreferDirect);
        *inner.release.0.lock().unwrap() = true;
        inner.release.1.notify_all();
        let deadline = Instant::now() + Duration::from_secs(2);
        while routing.sync_refresh_running.load(Ordering::SeqCst) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(5));
        }
        assert!(!routing.sync_refresh_running.load(Ordering::SeqCst));
        assert_eq!(routing.hint.get(), RouteHintState::PreferDirect);
        assert_eq!(inner.calls.load(Ordering::SeqCst), 2);
    }
}
