//! Direct/WebVPN 地址策略与可审计的重定向解析。
#![allow(
    clippy::missing_errors_doc,
    clippy::map_unwrap_or,
    clippy::duration_suboptimal_units
)]

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
use std::net::{IpAddr, SocketAddr};
#[cfg(any(not(feature = "ux-sim"), feature = "test-contract"))]
use std::net::{TcpStream, ToSocketAddrs};
use std::sync::{
    Arc, Condvar, Mutex,
    atomic::{AtomicU64, Ordering},
};
use std::time::{Duration, Instant};

use futures_util::future::BoxFuture;
use serde::Serialize;
use tokio::sync::watch;
use url::Url;

use crate::connection_codec::{decrypt_host, encrypt_host};
use crate::domain::{ConnectionMode, RoutePolicy};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};

pub(crate) const WEBVPN_HOST: &str = "d.buaa.edu.cn";
#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
const GATEWAY_HOST: &str = "gw.buaa.edu.cn";
#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
const GATEWAY_PORT: u16 = 80;
pub(crate) mod control;
#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
const DEFAULT_GATEWAY_CACHE_TTL: Duration = Duration::from_secs(3);

/// 探测北航校园网关得到的三态结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum NetworkState {
    /// 至少一个解析出的网关地址接受了 TCP 连接。
    Campus,
    /// 域名解析、地址发现、连接或总预算失败。
    OffCampus,
    /// 探测自身发生内部失败，或诊断探测注入了该状态。
    Unknown,
}

/// 路由解析使用的可注入网关可达性探测器。
pub trait GatewayProbe: Send + Sync {
    /// 在一个总预算内探测网关 TCP 可达性。
    fn probe(&self, budget: Duration) -> NetworkState;

    fn probe_async_native(&self, _budget: Duration) -> Option<BoxFuture<'static, NetworkState>> {
        None
    }
}

impl GatewayProbe for Box<dyn GatewayProbe> {
    fn probe(&self, budget: Duration) -> NetworkState {
        self.as_ref().probe(budget)
    }

    fn probe_async_native(&self, budget: Duration) -> Option<BoxFuture<'static, NetworkState>> {
        self.as_ref().probe_async_native(budget)
    }
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract"))]
/// 探测 `gw.buaa.edu.cn:80` 的 TCP 可达性；只尝试解析到 `10.0.0.0/8` 的 IPv4 地址。
#[derive(Clone, Copy, Debug, Default)]
pub struct SystemGatewayProbe;

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract"))]
impl GatewayProbe for SystemGatewayProbe {
    fn probe(&self, budget: Duration) -> NetworkState {
        if cfg!(feature = "ux-sim") {
            return NetworkState::Unknown;
        }
        run_gateway_probe_worker(budget, |deadline| {
            probe_gateway_until(
                deadline,
                |host, port| (host, port).to_socket_addrs().map(Iterator::collect),
                |address, remaining| TcpStream::connect_timeout(&address, remaining).is_ok(),
                Instant::now,
            )
        })
    }

    fn probe_async_native(&self, budget: Duration) -> Option<BoxFuture<'static, NetworkState>> {
        Some(Box::pin(probe_with_budget(budget, async {
            if cfg!(feature = "ux-sim") {
                return NetworkState::Unknown;
            }
            let Ok(addresses) = tokio::net::lookup_host((GATEWAY_HOST, GATEWAY_PORT)).await else {
                return NetworkState::OffCampus;
            };
            for address in addresses.filter(is_campus_gateway_address) {
                if tokio::net::TcpStream::connect(address).await.is_ok() {
                    return NetworkState::Campus;
                }
            }
            NetworkState::OffCampus
        })))
    }
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
async fn probe_with_budget(
    budget: Duration,
    work: impl Future<Output = NetworkState>,
) -> NetworkState {
    tokio::time::timeout(budget, work)
        .await
        .unwrap_or(NetworkState::OffCampus)
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
const MAX_SYNC_PROBE_THREADS: usize = 4;

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
struct ActiveSyncProbeGuard(&'static std::sync::atomic::AtomicUsize);

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
impl Drop for ActiveSyncProbeGuard {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
fn run_gateway_probe_worker<Worker>(budget: Duration, worker: Worker) -> NetworkState
where
    Worker: FnOnce(Instant) -> NetworkState + Send + 'static,
{
    static ACTIVE: std::sync::atomic::AtomicUsize = std::sync::atomic::AtomicUsize::new(0);
    if budget.is_zero() {
        return NetworkState::OffCampus;
    }
    let Some(deadline) = Instant::now().checked_add(budget) else {
        return NetworkState::Unknown;
    };
    if ACTIVE
        .try_update(Ordering::AcqRel, Ordering::Acquire, |count| {
            (count < MAX_SYNC_PROBE_THREADS).then_some(count + 1)
        })
        .is_err()
    {
        return NetworkState::Unknown;
    }
    let guard = ActiveSyncProbeGuard(&ACTIVE);
    let (sender, receiver) = std::sync::mpsc::sync_channel(1);
    let spawned = std::thread::Builder::new()
        .name("ubaa-gateway-probe".into())
        .spawn(move || {
            let _guard = guard;
            if Instant::now() < deadline {
                let _ = sender.send(worker(deadline));
            }
        });
    if spawned.is_err() {
        return NetworkState::Unknown;
    }

    let remaining = deadline.saturating_duration_since(Instant::now());
    if remaining.is_zero() {
        return NetworkState::OffCampus;
    }
    receiver
        .recv_timeout(remaining)
        .unwrap_or(NetworkState::OffCampus)
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
fn probe_gateway_until<Resolve, Connect, Clock>(
    deadline: Instant,
    resolve: Resolve,
    mut connect: Connect,
    mut now: Clock,
) -> NetworkState
where
    Resolve: FnOnce(&str, u16) -> std::io::Result<Vec<SocketAddr>>,
    Connect: FnMut(SocketAddr, Duration) -> bool,
    Clock: FnMut() -> Instant,
{
    let Ok(addresses) = resolve(GATEWAY_HOST, GATEWAY_PORT) else {
        return NetworkState::OffCampus;
    };
    // 代理的 fake-ip（如 198.18.0.0/15）会让任意 TCP 连接成功，只有校内私网地址才算校园网证据。
    for address in addresses.into_iter().filter(is_campus_gateway_address) {
        let remaining = deadline.saturating_duration_since(now());
        if remaining.is_zero() {
            return NetworkState::OffCampus;
        }
        if connect(address, remaining) {
            return NetworkState::Campus;
        }
    }
    NetworkState::OffCampus
}

#[cfg(any(not(feature = "ux-sim"), feature = "test-contract", test))]
fn is_campus_gateway_address(address: &SocketAddr) -> bool {
    matches!(address.ip(), IpAddr::V4(ip) if ip.octets()[0] == 10)
}

struct InFlightProbe {
    revision: u64,
    watch_tx: watch::Sender<Option<NetworkState>>,
    sync_done: (Mutex<Option<NetworkState>>, Condvar),
}

struct ProbeCacheState {
    cached: Option<(Instant, NetworkState, u64)>,
    in_flight: Option<Arc<InFlightProbe>>,
}

enum ProbeStep {
    Hit(NetworkState),
    Join(Arc<InFlightProbe>, watch::Receiver<Option<NetworkState>>),
    Lead(Arc<InFlightProbe>),
}

struct SlotFinishGuard<'a, P> {
    probe: &'a CachingGatewayProbe<P>,
    slot: &'a Arc<InFlightProbe>,
    finished: bool,
}

impl<P> Drop for SlotFinishGuard<'_, P> {
    fn drop(&mut self) {
        if !self.finished {
            let _ = self
                .probe
                .finish_slot(self.slot, NetworkState::Unknown, false);
        }
    }
}

/// 进程内网关结果缓存，生产 TTL 为 3 秒。
pub struct CachingGatewayProbe<P> {
    inner: P,
    ttl: Duration,
    state: Mutex<ProbeCacheState>,
    revision: AtomicU64,
}

impl<P> CachingGatewayProbe<P> {
    /// 使用调用方指定的 TTL 构造缓存；生产环境使用 3 秒。
    #[must_use]
    pub fn new(inner: P, ttl: Duration) -> Self {
        Self {
            inner,
            ttl,
            state: Mutex::new(ProbeCacheState {
                cached: None,
                in_flight: None,
            }),
            revision: AtomicU64::new(0),
        }
    }

    pub(crate) fn invalidate(&self) {
        self.revision.fetch_add(1, Ordering::SeqCst);
    }

    #[cfg(any(not(feature = "ux-sim"), feature = "test-contract"))]
    /// 使用合同规定的 3 秒 TTL 构造缓存。
    #[must_use]
    pub fn with_default_ttl(inner: P) -> Self {
        Self::new(inner, DEFAULT_GATEWAY_CACHE_TTL)
    }

    fn begin_probe(&self) -> Option<ProbeStep> {
        let now = Instant::now();
        let mut guard = self.state.lock().ok()?;
        let revision = self.revision.load(Ordering::SeqCst);
        if let Some((at, state, cached_revision)) = guard.cached
            && revision == cached_revision
            && now.saturating_duration_since(at) < self.ttl
        {
            return Some(ProbeStep::Hit(state));
        }
        if let Some(slot) = &guard.in_flight
            && slot.revision == revision
        {
            return Some(ProbeStep::Join(Arc::clone(slot), slot.watch_tx.subscribe()));
        }
        let (watch_tx, _rx) = watch::channel(None);
        let slot = Arc::new(InFlightProbe {
            revision,
            watch_tx,
            sync_done: (Mutex::new(None), Condvar::new()),
        });
        guard.in_flight = Some(Arc::clone(&slot));
        Some(ProbeStep::Lead(slot))
    }

    fn finish_slot(
        &self,
        slot: &Arc<InFlightProbe>,
        raw_state: NetworkState,
        cache_result: bool,
    ) -> NetworkState {
        let resolved = if let Ok(mut guard) = self.state.lock() {
            if guard
                .in_flight
                .as_ref()
                .is_some_and(|current| Arc::ptr_eq(current, slot))
            {
                guard.in_flight = None;
            }
            if slot.revision == self.revision.load(Ordering::SeqCst) {
                if cache_result {
                    guard.cached = Some((Instant::now(), raw_state, slot.revision));
                }
                raw_state
            } else {
                NetworkState::Unknown
            }
        } else {
            NetworkState::Unknown
        };
        if let Ok(mut done) = slot.sync_done.0.lock() {
            *done = Some(resolved);
            slot.sync_done.1.notify_all();
        }
        let _ = slot.watch_tx.send(Some(resolved));
        resolved
    }
}

impl<P: GatewayProbe + 'static> CachingGatewayProbe<P> {
    /// 在不阻塞 Tokio 工作线程的前提下执行缓存/合并网关探测。
    pub(crate) async fn probe_async(self: &Arc<Self>, budget: Duration) -> NetworkState {
        match self.begin_probe() {
            None => NetworkState::Unknown,
            Some(ProbeStep::Hit(state)) => state,
            Some(ProbeStep::Join(_slot, mut rx)) => loop {
                if let Some(state) = *rx.borrow_and_update() {
                    return state;
                }
                if rx.changed().await.is_err() {
                    return NetworkState::Unknown;
                }
            },
            Some(ProbeStep::Lead(slot)) => {
                if let Ok(handle) = tokio::runtime::Handle::try_current() {
                    let probe = Arc::clone(self);
                    let slot_for_task = Arc::clone(&slot);
                    if let Some(work) = self.inner.probe_async_native(budget) {
                        return handle
                            .spawn(async move {
                                let mut guard = SlotFinishGuard {
                                    probe: &probe,
                                    slot: &slot_for_task,
                                    finished: false,
                                };
                                let raw = work.await;
                                let resolved = probe.finish_slot(&slot_for_task, raw, true);
                                guard.finished = true;
                                resolved
                            })
                            .await
                            .unwrap_or(NetworkState::Unknown);
                    }
                    return handle
                        .spawn_blocking(move || {
                            let mut guard = SlotFinishGuard {
                                probe: &probe,
                                slot: &slot_for_task,
                                finished: false,
                            };
                            let raw = probe.inner.probe(budget);
                            let resolved = probe.finish_slot(&slot_for_task, raw, true);
                            guard.finished = true;
                            resolved
                        })
                        .await
                        .unwrap_or(NetworkState::Unknown);
                }
                let mut guard = SlotFinishGuard {
                    probe: self,
                    slot: &slot,
                    finished: false,
                };
                let raw = self.inner.probe(budget);
                let resolved = self.finish_slot(&slot, raw, true);
                guard.finished = true;
                resolved
            }
        }
    }
}

impl<P: GatewayProbe> GatewayProbe for CachingGatewayProbe<P> {
    fn probe(&self, budget: Duration) -> NetworkState {
        match self.begin_probe() {
            None => NetworkState::Unknown,
            Some(ProbeStep::Hit(state)) => state,
            Some(ProbeStep::Join(slot, _rx)) => {
                let (lock, condvar) = &slot.sync_done;
                let Ok(done) = lock.lock() else {
                    return NetworkState::Unknown;
                };
                condvar
                    .wait_timeout_while(done, budget, |state| state.is_none())
                    .map_or(NetworkState::Unknown, |(state, _)| {
                        state.unwrap_or(NetworkState::OffCampus)
                    })
            }
            Some(ProbeStep::Lead(slot)) => {
                let mut guard = SlotFinishGuard {
                    probe: self,
                    slot: &slot,
                    finished: false,
                };
                let state = self.inner.probe(budget);
                let resolved = self.finish_slot(&slot, state, true);
                guard.finished = true;
                resolved
            }
        }
    }
}

/// 可安全暴露到诊断信息和 JSON 的路线决策元数据。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct RouteDiagnostic {
    /// 本次决策观察到的网关可达性状态。
    pub network: NetworkState,
    /// 根据策略和矩阵选择的初始路线。
    pub initial_route: ConnectionMode,
    /// 预检查回退后的最终路线。
    pub mode: ConnectionMode,
    /// 是否由另一条就绪路线替代了初始路线。
    pub used_fallback: bool,
}

impl RouteDiagnostic {
    /// 构造不使用回退的诊断信息。
    #[must_use]
    pub const fn new(network: NetworkState, mode: ConnectionMode) -> Self {
        Self {
            network,
            initial_route: mode,
            mode,
            used_fallback: false,
        }
    }
}

/// 已解析路线及安全诊断信息。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct RouteResolution {
    /// 本次操作选择的具体连接路线。
    pub mode: ConnectionMode,
    /// 配置回退后的用户策略。
    pub policy: RoutePolicy,
    /// 安全决策元数据。
    pub diagnostic: RouteDiagnostic,
}

/// 根据有效策略和矩阵行解析唯一初始路线。
/// 冻结 SSO/用户中心认证流程中观察到的主机。
#[derive(Clone, Debug)]
pub struct AuthHostPolicy {
    allowed: &'static [&'static str],
}

impl Default for AuthHostPolicy {
    fn default() -> Self {
        Self {
            allowed: &["sso.buaa.edu.cn", "uc.buaa.edu.cn", WEBVPN_HOST],
        }
    }
}

impl AuthHostPolicy {
    /// 检查不区分大小写的精确认证主机。
    #[must_use]
    pub fn allows(&self, host: &str) -> bool {
        self.allowed
            .iter()
            .any(|allowed| host.eq_ignore_ascii_case(allowed))
    }
}

/// 检查绝对认证地址是否使用允许的协议和已验证主机。
#[must_use]
pub fn is_allowed_auth_host(url: &str) -> bool {
    Url::parse(url)
        .ok()
        .and_then(|parsed| {
            parsed.host_str().map(|host| {
                is_valid_auth_target(&parsed, &["sso.buaa.edu.cn", "uc.buaa.edu.cn"], false, &[])
                    && AuthHostPolicy::default().allows(host)
            })
        })
        .unwrap_or(false)
}

/// 检查重定向 URL 的协议、用户信息和端口是否处于可验证范围。
///
/// 上游功能可能使用自定义端口，因此调用方需要通过 `allowed_ports` 明确声明
/// 这些端口。认证主机默认只接受协议默认端口，网关另有更严格的 HTTPS 要求。
pub(crate) fn is_valid_auth_target(
    url: &Url,
    allowed_hosts: &[&str],
    require_https: bool,
    allowed_ports: &[u16],
) -> bool {
    is_allowed_auth_scheme(url)
        && (!require_https || url.scheme() == "https")
        && url.username().is_empty()
        && url.password().is_none()
        && url.port().is_none_or(|port| {
            (url.scheme() == "https" && allowed_ports.contains(&port))
                || matches!((url.scheme(), port), ("http", 80) | ("https", 443))
        })
        && url.host_str().is_some_and(|host| {
            allowed_hosts
                .iter()
                .any(|allowed| host.eq_ignore_ascii_case(allowed))
        })
}

/// 检查不带主机白名单的安全重定向 authority。
pub(crate) fn is_safe_redirect_authority(url: &Url) -> bool {
    is_allowed_auth_scheme(url)
        && url.username().is_empty()
        && url.password().is_none()
        && url
            .port()
            .is_none_or(|port| matches!((url.scheme(), port), ("http", 80) | ("https", 443)))
}

/// `WebVPN` 网关本身只能通过 HTTPS 默认端口访问。
pub(crate) fn is_valid_webvpn_gateway(url: &Url) -> bool {
    is_safe_redirect_authority(url)
        && url.scheme() == "https"
        && url
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
}

#[track_caller]
fn permission_error(message: &'static str) -> UbaaError {
    UbaaError::new(
        ErrorCode::PermissionDenied,
        ErrorKind::Authentication,
        false,
        message,
    )
}

/// 将上游直连地址转换为已验证的北航 `WebVPN` 格式。
///
/// # Errors
///
/// 解析地址没有可用主机时返回上游协议错误。
pub fn to_webvpn_url(url: &str) -> Result<String> {
    let Ok(parsed) = Url::parse(url) else {
        return Ok(url.to_string());
    };
    if parsed
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        if !is_valid_webvpn_gateway(&parsed) {
            return Err(permission_error(
                "WebVPN 网关必须使用 HTTPS 默认端口且不得包含用户信息",
            ));
        }
        return Ok(url.to_string());
    }
    if !parsed.username().is_empty() || parsed.password().is_some() {
        return Err(permission_error("重定向 URL 不得包含用户信息"));
    }
    let host = parsed
        .host_str()
        .ok_or_else(|| protocol_error("URL has no host"))?;
    let protocol = match parsed.port() {
        None => parsed.scheme().to_string(),
        Some(port)
            if (parsed.scheme() == "http" && port == 80)
                || (parsed.scheme() == "https" && port == 443) =>
        {
            parsed.scheme().to_string()
        }
        Some(port) => format!("{}-{port}", parsed.scheme()),
    };
    let encrypted_host = encrypt_host(host);
    let path = parsed.path();
    let query = parsed
        .query()
        .filter(|query| !query.is_empty())
        .map_or_else(String::new, |query| format!("?{query}"));
    let fragment = parsed
        .fragment()
        .filter(|fragment| !fragment.is_empty())
        .map_or_else(String::new, |fragment| format!("#{fragment}"));
    Ok(format!(
        "https://{WEBVPN_HOST}/{protocol}/{encrypted_host}{path}{query}{fragment}"
    ))
}

/// 将已验证的 `WebVPN` 地址还原为上游直连形式。
///
/// # Errors
///
/// 网关地址或已解码的包装无效时返回错误。
pub fn from_webvpn_url(url: &str) -> Result<String> {
    let Ok(parsed) = Url::parse(url) else {
        return Ok(url.to_string());
    };
    match decode_webvpn_address(&parsed)? {
        WebVpnAddress::Original | WebVpnAddress::InvalidWrapper => Ok(url.to_string()),
        WebVpnAddress::Upstream(direct) => Ok(direct),
    }
}

pub(crate) enum WebVpnAddress {
    Original,
    InvalidWrapper,
    Upstream(String),
}

pub(crate) fn decode_webvpn_address(parsed: &Url) -> Result<WebVpnAddress> {
    if !parsed
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        return Ok(WebVpnAddress::Original);
    }
    if !is_valid_webvpn_gateway(parsed) {
        return Err(permission_error(
            "WebVPN 网关必须使用 HTTPS 默认端口且不得包含用户信息",
        ));
    }

    let (protocol, payload) = webvpn_path_parts(parsed.path());
    let encrypted_host = payload.split('/').next().unwrap_or_default();
    let Ok(host) = decrypt_host(encrypted_host) else {
        return Ok(if is_webvpn_protocol(protocol) {
            WebVpnAddress::InvalidWrapper
        } else {
            WebVpnAddress::Original
        });
    };
    let host = url::Host::parse(&host).map_err(|_| protocol_error("WebVPN 上游主机无效"))?;
    let (scheme, port) = match protocol.split_once('-') {
        None => (protocol, None),
        Some((scheme, suffix)) => (
            scheme,
            Some(
                suffix
                    .parse::<u16>()
                    .map_err(|_| protocol_error("WebVPN 协议端口段无效"))?,
            ),
        ),
    };
    let authority = port.map_or_else(
        || format!("{scheme}://{host}"),
        |port| format!("{scheme}://{host}:{port}"),
    );
    // 只移除网关协议与加密主机前缀，保留业务路径的尾斜杠和重复斜杠。
    let path = &payload[encrypted_host.len()..];
    let query = parsed
        .query()
        .filter(|query| !query.is_empty())
        .map_or_else(String::new, |query| format!("?{query}"));
    let fragment = parsed
        .fragment()
        .filter(|fragment| !fragment.is_empty())
        .map_or_else(String::new, |fragment| format!("#{fragment}"));
    Ok(WebVpnAddress::Upstream(format!(
        "{authority}{path}{query}{fragment}"
    )))
}

/// 解析业务登录跳转：先识别网关包装，普通相对路径仍基于直连业务地址。
pub(crate) fn business_redirect_target(current: &str, location: &str) -> Result<Url> {
    let current = Url::parse(current).map_err(|_| protocol_error("业务跳转基址无效"))?;
    let explicit_wrapper_path =
        location.starts_with('/') && is_webvpn_protocol(webvpn_path_parts(location).0);
    if Url::parse(location).is_err() && !location.starts_with("//") && !explicit_wrapper_path {
        let direct_base = from_webvpn_url(current.as_str())?;
        let base = Url::parse(&direct_base).map_err(|_| protocol_error("业务跳转基址无效"))?;
        return if location.is_empty() {
            Ok(base)
        } else {
            base.join(location)
                .map_err(|_| protocol_error("业务跳转目标无效"))
        };
    }
    let routed = current
        .join(location)
        .map_err(|_| protocol_error("业务跳转目标无效"))?;
    match decode_webvpn_address(&routed)? {
        WebVpnAddress::Original => Ok(routed),
        WebVpnAddress::InvalidWrapper => Err(protocol_error("业务跳转的 WebVPN 主机载荷无效")),
        WebVpnAddress::Upstream(direct) => {
            Url::parse(&direct).map_err(|_| protocol_error("业务跳转上游地址无效"))
        }
    }
}

fn webvpn_path_parts(path: &str) -> (&str, &str) {
    let path = path.trim_start_matches('/');
    let (protocol, payload) = path.split_once('/').unwrap_or((path, ""));
    (protocol, payload.trim_start_matches('/'))
}

fn is_webvpn_protocol(segment: &str) -> bool {
    matches!(segment, "http" | "https" | "ws" | "wss")
        || ["http-", "https-", "ws-", "wss-"]
            .iter()
            .any(|prefix| segment.starts_with(prefix))
}

/// 应用当前连接策略解析一次手动重定向。
///
/// # Errors
///
/// 重定向格式错误或未验证时返回权限错误或上游协议错误。
pub fn resolve_redirect(current_url: &str, location: &str, mode: ConnectionMode) -> Result<String> {
    let resolved = upstream_redirect_target(current_url, location)?;
    let allowed = if resolved
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        mode == ConnectionMode::WebVpn && is_valid_webvpn_gateway(&resolved)
    } else {
        is_allowed_auth_host(resolved.as_str())
    };
    if !allowed {
        return Err(UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            false,
            "redirect host is not allowed",
        ));
    }
    if mode == ConnectionMode::WebVpn
        && !resolved
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        to_webvpn_url(resolved.as_str())
    } else {
        Ok(resolved.to_string())
    }
}

/// 先还原网关包装，再供调用方用各自的主机白名单校验。
/// 只升级已由成功登录链证实的 SSO 默认 HTTP 端口，不重编码 service。
pub(crate) fn upstream_redirect_target(current_url: &str, location: &str) -> Result<Url> {
    let current =
        Url::parse(current_url).map_err(|_| protocol_error("invalid current redirect URL"))?;
    let resolved = current
        .join(location)
        .map_err(|_| protocol_error("invalid redirect Location"))?;
    if resolved
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
        && !is_valid_webvpn_gateway(&resolved)
    {
        return Err(permission_error(
            "WebVPN 网关必须使用 HTTPS 默认端口且不得包含用户信息",
        ));
    }
    let mut upstream = Url::parse(&from_webvpn_url(resolved.as_str())?)
        .map_err(|_| protocol_error("上游跳转地址无效"))?;
    if !is_allowed_auth_scheme(&resolved) || !is_allowed_auth_scheme(&upstream) {
        return Err(UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            false,
            "redirect scheme is not allowed",
        ));
    }
    if upstream.scheme() == "http"
        && upstream
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"))
        && upstream.port_or_known_default() == Some(80)
    {
        upstream
            .set_scheme("https")
            .map_err(|()| protocol_error("SSO 跳转协议无效"))?;
    }
    Ok(upstream)
}

/// 判断 URL 是否指向已验证的 SSO 主机；网关包装会先还原。
pub(crate) fn is_sso_url(candidate: &str) -> bool {
    let direct = from_webvpn_url(candidate).unwrap_or_else(|_| candidate.to_owned());
    Url::parse(&direct)
        .is_ok_and(|url| is_valid_auth_target(&url, &["sso.buaa.edu.cn"], false, &[]))
}

/// 解析响应的相对 Location，并判断目标是否指向 SSO。
pub(crate) fn response_location_targets_sso(response: &crate::ports::HttpResponse) -> bool {
    response.header_first("location").is_some_and(|location| {
        let resolved = Url::parse(&response.final_url)
            .ok()
            .and_then(|base| base.join(location).ok())
            .map_or_else(|| location.to_owned(), |target| target.to_string());
        is_sso_url(&resolved)
    })
}

fn is_allowed_auth_scheme(url: &Url) -> bool {
    matches!(url.scheme(), "http" | "https")
}

#[track_caller]
fn protocol_error(message: impl Into<String>) -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        message,
    )
}

#[cfg(test)]
mod contract_tests;

#[cfg(test)]
mod gateway_probe_tests {
    use std::collections::VecDeque;
    use std::io;
    use std::net::{Ipv4Addr, Ipv6Addr, SocketAddr};
    use std::time::{Duration, Instant};

    use super::{
        DEFAULT_GATEWAY_CACHE_TTL, GATEWAY_HOST, GATEWAY_PORT, NetworkState, probe_gateway_until,
        run_gateway_probe_worker,
    };

    fn test_address(port: u16) -> SocketAddr {
        SocketAddr::from((Ipv4Addr::new(10, 0, 0, 1), port))
    }

    #[test]
    fn gateway_probe_uses_the_fixed_target_and_one_deadline_for_all_addresses() {
        let first = test_address(10001);
        let second = test_address(10002);
        let started = Instant::now();
        let deadline = started + Duration::from_millis(500);
        let mut times = VecDeque::from([
            started + Duration::from_millis(100),
            started + Duration::from_millis(450),
        ]);
        let mut attempts = Vec::new();

        let state = probe_gateway_until(
            deadline,
            |host, port| {
                assert_eq!(host, GATEWAY_HOST);
                assert_eq!(port, GATEWAY_PORT);
                Ok(vec![first, second])
            },
            |address, remaining| {
                attempts.push((address, remaining));
                address == second
            },
            || times.pop_front().expect("one clock value per address"),
        );

        assert_eq!(state, NetworkState::Campus);
        assert_eq!(
            attempts,
            vec![
                (first, Duration::from_millis(400)),
                (second, Duration::from_millis(50)),
            ]
        );
    }

    #[test]
    fn fake_ip_gateway_resolution_is_off_campus_without_connecting() {
        let fake_ip = SocketAddr::from((Ipv4Addr::new(198, 18, 0, 33), GATEWAY_PORT));
        let state = probe_gateway_until(
            Instant::now() + Duration::from_millis(500),
            |_, _| Ok(vec![fake_ip]),
            |_, _| -> bool { panic!("non-campus address must not be attempted") },
            Instant::now,
        );

        assert_eq!(state, NetworkState::OffCampus);
    }

    #[test]
    fn only_ten_slash_eight_gateway_addresses_are_attempted() {
        let fake_ip = SocketAddr::from((Ipv4Addr::new(198, 18, 0, 33), GATEWAY_PORT));
        let ipv6 = SocketAddr::from((Ipv6Addr::LOCALHOST, GATEWAY_PORT));
        let campus = test_address(GATEWAY_PORT);
        let started = Instant::now();
        let mut attempts = Vec::new();
        let state = probe_gateway_until(
            started + Duration::from_millis(500),
            |_, _| Ok(vec![fake_ip, ipv6, campus]),
            |address, _| {
                attempts.push(address);
                true
            },
            || started,
        );

        assert_eq!(state, NetworkState::Campus);
        assert_eq!(attempts, vec![campus]);
    }

    #[test]
    fn gateway_resolution_failure_is_off_campus() {
        let state = probe_gateway_until(
            Instant::now() + Duration::from_millis(500),
            |_, _| Err(io::Error::other("synthetic resolution failure")),
            |_, _| -> bool { panic!("connection must not be attempted") },
            Instant::now,
        );

        assert_eq!(state, NetworkState::OffCampus);
    }

    #[test]
    fn gateway_resolution_with_no_addresses_is_off_campus() {
        let state = probe_gateway_until(
            Instant::now() + Duration::from_millis(500),
            |_, _| Ok(Vec::<SocketAddr>::new()),
            |_, _| -> bool { panic!("connection must not be attempted") },
            Instant::now,
        );

        assert_eq!(state, NetworkState::OffCampus);
    }

    #[test]
    fn expired_total_budget_skips_remaining_addresses() {
        let address = test_address(10001);
        let deadline = Instant::now();
        let state = probe_gateway_until(
            deadline,
            |_, _| Ok(vec![address]),
            |_, _| -> bool { panic!("connection must not exceed the shared deadline") },
            || deadline,
        );

        assert_eq!(state, NetworkState::OffCampus);
    }

    #[test]
    fn failed_connections_to_every_address_are_off_campus() {
        let first = test_address(10001);
        let second = test_address(10002);
        let started = Instant::now();
        let mut attempts = Vec::new();
        let state = probe_gateway_until(
            started + Duration::from_millis(500),
            |_, _| Ok(vec![first, second]),
            |address, _| {
                attempts.push(address);
                false
            },
            || started,
        );

        assert_eq!(state, NetworkState::OffCampus);
        assert_eq!(attempts, vec![first, second]);
    }

    #[test]
    fn caller_timeout_is_off_campus_even_when_worker_finishes_later() {
        let state = run_gateway_probe_worker(Duration::from_millis(5), |_| {
            std::thread::sleep(Duration::from_millis(50));
            NetworkState::Campus
        });

        assert_eq!(state, NetworkState::OffCampus);
    }

    #[tokio::test]
    async fn native_probe_timeout_and_leader_cancel_keep_slot_healthy() {
        struct Pending;
        impl super::GatewayProbe for Pending {
            fn probe(&self, _: Duration) -> NetworkState {
                panic!("原生探测不应调用同步入口")
            }
            fn probe_async_native(
                &self,
                budget: Duration,
            ) -> Option<super::BoxFuture<'static, NetworkState>> {
                Some(Box::pin(super::probe_with_budget(
                    budget,
                    std::future::pending(),
                )))
            }
        }
        struct DelayedCampus(std::sync::Arc<tokio::sync::Notify>);
        impl super::GatewayProbe for DelayedCampus {
            fn probe(&self, _: Duration) -> NetworkState {
                panic!("原生探测不应调用同步入口")
            }
            fn probe_async_native(
                &self,
                budget: Duration,
            ) -> Option<super::BoxFuture<'static, NetworkState>> {
                let gate = std::sync::Arc::clone(&self.0);
                Some(Box::pin(super::probe_with_budget(budget, async move {
                    gate.notified().await;
                    NetworkState::Campus
                })))
            }
        }

        let inner: Box<dyn super::GatewayProbe> = Box::new(Pending);
        let probe = std::sync::Arc::new(super::CachingGatewayProbe::new(
            inner,
            Duration::from_secs(1),
        ));
        let budget = Duration::from_millis(10);
        let (first, second) = tokio::time::timeout(Duration::from_secs(1), async {
            tokio::join!(
                biased;
                probe.probe_async(budget),
                probe.probe_async(Duration::from_secs(5))
            )
        })
        .await
        .unwrap();
        assert_eq!([first, second], [NetworkState::OffCampus; 2]);

        let gate = std::sync::Arc::new(tokio::sync::Notify::new());
        let delayed = std::sync::Arc::new(super::CachingGatewayProbe::new(
            DelayedCampus(std::sync::Arc::clone(&gate)),
            Duration::from_secs(3),
        ));
        let cancelled = tokio::time::timeout(
            Duration::from_millis(5),
            delayed.probe_async(Duration::from_millis(500)),
        )
        .await;
        assert!(cancelled.is_err());
        let joiner = tokio::spawn({
            let delayed = std::sync::Arc::clone(&delayed);
            async move { delayed.probe_async(Duration::from_millis(500)).await }
        });
        tokio::task::yield_now().await;
        gate.notify_waiters();
        assert_eq!(joiner.await.unwrap(), NetworkState::Campus);
        assert_eq!(
            delayed.probe_async(Duration::from_millis(500)).await,
            NetworkState::Campus
        );
    }

    #[test]
    fn 生产网关缓存采用三秒有效期() {
        assert_eq!(DEFAULT_GATEWAY_CACHE_TTL, Duration::from_secs(3));
    }
}
