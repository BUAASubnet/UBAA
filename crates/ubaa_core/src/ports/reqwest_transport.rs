//! 启用 TLS 校验、限制响应大小的 Reqwest 生产传输。

use std::collections::BTreeMap;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU64, Ordering},
};
use std::time::{Duration, Instant};

use async_trait::async_trait;

use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::time::RealTimestamp;

use super::{HttpMethod, HttpRequest, HttpResponse, HttpTransport, is_single_use_signin_request};

#[path = "reqwest_transport_diagnostic.rs"]
mod diagnostic;

#[cfg(test)]
#[path = "reqwest_transport_compression_tests.rs"]
mod compression_tests;

#[cfg(test)]
#[path = "reqwest_object_tests.rs"]
mod object_tests;

/// 完整缓冲 HTTP 正文的默认上限。
///
/// 希冀详情中的长代码文本使用单独预算，文件对象使用专用流式端口。
/// 这些是本机资源预算，不是上游协议大小声明。
const MAX_RESPONSE_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_JUDGE_DETAIL_BODY_BYTES: usize = 16 * 1024 * 1024;

const POOL_IDLE_TIMEOUT: Duration = Duration::from_secs(25);
const SLEEP_GAP_THRESHOLD: Duration = Duration::from_secs(5);

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct ClientProfile {
    connect_timeout: Duration,
    read_timeout: Duration,
    timeout: Duration,
    #[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
    tcp_user_timeout: Duration,
}

impl ClientProfile {
    const ORDINARY: Self = Self {
        connect_timeout: Duration::from_secs(8),
        read_timeout: Duration::from_secs(30),
        timeout: Duration::from_secs(30),
        #[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
        tcp_user_timeout: Duration::from_secs(30),
    };

    const IBUAA: Self = Self {
        connect_timeout: Duration::from_secs(3),
        read_timeout: Duration::from_secs(5),
        timeout: Duration::from_secs(8),
        #[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
        tcp_user_timeout: Duration::from_secs(8),
    };
}

#[derive(Debug)]
pub(in crate::ports) struct TransportClients {
    profile: ClientProfile,
    client: tokio::sync::OnceCell<reqwest::Client>,
    fast_connect_client: tokio::sync::OnceCell<reqwest::Client>,
    fast_single_attempt_client: tokio::sync::OnceCell<reqwest::Client>,
    signin_client: tokio::sync::OnceCell<reqwest::Client>,
    object_client: tokio::sync::OnceCell<reqwest::Client>,
    #[cfg(test)]
    builds: std::sync::atomic::AtomicUsize,
}

#[derive(Clone, Copy)]
enum ClientKind {
    Ordinary {
        fast_connect: bool,
        single_attempt: bool,
    },
    Object,
}

impl ClientKind {
    fn build(self, profile: ClientProfile) -> Result<reqwest::Client> {
        match self {
            Self::Ordinary {
                fast_connect,
                single_attempt,
            } => {
                let mut builder = reqwest::Client::builder()
                    // 六端均不读取系统/环境 HTTP 代理，避免校园直连与本地服务被系统代理误劫持。
                    .no_proxy()
                    .redirect(reqwest::redirect::Policy::none())
                    // 只协商响应压缩；正文上限继续由流式解压后的累计字节数检查。
                    .gzip(true)
                    .pool_idle_timeout(Some(POOL_IDLE_TIMEOUT))
                    .connect_timeout(if fast_connect {
                        Duration::from_millis(1500)
                    } else {
                        profile.connect_timeout
                    })
                    .read_timeout(profile.read_timeout)
                    .timeout(profile.timeout)
                    .http2_keep_alive_interval(Some(Duration::from_secs(15)))
                    .http2_keep_alive_timeout(Duration::from_secs(5))
                    .http2_keep_alive_while_idle(true)
                    .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36 Edg/130.0.0.0");
                #[cfg(any(target_os = "android", target_os = "fuchsia", target_os = "linux"))]
                {
                    builder = builder.tcp_user_timeout(Some(profile.tcp_user_timeout));
                }
                if single_attempt {
                    builder = builder.retry(reqwest::retry::never());
                }
                builder.build().map_err(|_| {
                    crate::error::UbaaError::new(
                        crate::error::ErrorCode::InternalError,
                        crate::error::ErrorKind::Internal,
                        false,
                        "无法构造 HTTP 客户端",
                    )
                })
            }
            Self::Object => reqwest::Client::builder()
                .no_proxy()
                .redirect(reqwest::redirect::Policy::none())
                .retry(reqwest::retry::never())
                .gzip(false)
                .pool_idle_timeout(Some(POOL_IDLE_TIMEOUT))
                .connect_timeout(std::time::Duration::from_secs(10))
                .timeout(std::time::Duration::from_mins(10))
                .build()
                .map_err(|_| {
                    UbaaError::new(
                        ErrorCode::InternalError,
                        ErrorKind::Internal,
                        false,
                        "无法构造对象传输客户端",
                    )
                }),
        }
    }
}

impl TransportClients {
    fn empty(profile: ClientProfile) -> Self {
        Self {
            profile,
            client: tokio::sync::OnceCell::new(),
            fast_connect_client: tokio::sync::OnceCell::new(),
            fast_single_attempt_client: tokio::sync::OnceCell::new(),
            signin_client: tokio::sync::OnceCell::new(),
            object_client: tokio::sync::OnceCell::new(),
            #[cfg(test)]
            builds: std::sync::atomic::AtomicUsize::new(0),
        }
    }

    async fn slot<'a>(
        &'a self,
        cell: &'a tokio::sync::OnceCell<reqwest::Client>,
        kind: ClientKind,
    ) -> Result<&'a reqwest::Client> {
        cell.get_or_try_init(|| async move {
            #[cfg(test)]
            self.builds
                .fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            let profile = self.profile;
            tokio::task::spawn_blocking(move || kind.build(profile))
                .await
                .map_err(|_| {
                    UbaaError::new(
                        ErrorCode::InternalError,
                        ErrorKind::Internal,
                        false,
                        "无法构造 HTTP 客户端",
                    )
                })?
        })
        .await
    }

    pub(in crate::ports) async fn client(&self) -> Result<&reqwest::Client> {
        self.slot(
            &self.client,
            ClientKind::Ordinary {
                fast_connect: false,
                single_attempt: false,
            },
        )
        .await
    }

    pub(in crate::ports) async fn fast_connect_client(&self) -> Result<&reqwest::Client> {
        self.slot(
            &self.fast_connect_client,
            ClientKind::Ordinary {
                fast_connect: true,
                single_attempt: false,
            },
        )
        .await
    }

    async fn single_attempt_client(&self, fast_connect: bool) -> Result<&reqwest::Client> {
        if fast_connect {
            self.slot(
                &self.fast_single_attempt_client,
                ClientKind::Ordinary {
                    fast_connect: true,
                    single_attempt: true,
                },
            )
            .await
        } else {
            self.signin_client().await
        }
    }

    pub(in crate::ports) async fn signin_client(&self) -> Result<&reqwest::Client> {
        self.slot(
            &self.signin_client,
            ClientKind::Ordinary {
                fast_connect: false,
                single_attempt: true,
            },
        )
        .await
    }

    pub(in crate::ports) async fn object_client(&self) -> Result<&reqwest::Client> {
        self.slot(&self.object_client, ClientKind::Object).await
    }

    #[cfg(test)]
    fn build_count(&self) -> usize {
        self.builds.load(std::sync::atomic::Ordering::Relaxed)
    }
}

#[derive(Debug)]
struct VersionedClients {
    last_activity: Option<RealTimestamp>,
    generation: u64,
    clients: Arc<TransportClients>,
}

/// 启用 TLS 校验且禁用重定向的生产传输。
#[derive(Clone, Debug)]
pub struct ReqwestTransport {
    desired_generation: Arc<AtomicU64>,
    state: Arc<Mutex<VersionedClients>>,
    #[cfg(test)]
    now: Option<RealTimestamp>,
}

impl Default for ReqwestTransport {
    fn default() -> Self {
        Self::new()
    }
}
impl ReqwestTransport {
    /// 使用已验证的浏览器 User-Agent 构造生产客户端。
    #[must_use]
    pub fn new() -> Self {
        Self::with_clients(TransportClients::empty(ClientProfile::ORDINARY))
    }

    /// 为 ibuaa 快速认证使用独立的短超时连接池。
    #[must_use]
    pub fn for_ibuaa() -> Self {
        Self::with_clients(TransportClients::empty(ClientProfile::IBUAA))
    }

    fn with_clients(clients: TransportClients) -> Self {
        Self {
            desired_generation: Arc::new(AtomicU64::new(0)),
            state: Arc::new(Mutex::new(VersionedClients {
                generation: 0,
                last_activity: None,
                clients: Arc::new(clients),
            })),
            #[cfg(test)]
            now: None,
        }
    }

    #[cfg(test)]
    pub(super) fn from_clients(
        client: reqwest::Client,
        fast_connect_client: reqwest::Client,
        signin_client: reqwest::Client,
        object_client: reqwest::Client,
    ) -> Self {
        Self::with_clients(TransportClients {
            client: tokio::sync::OnceCell::new_with(Some(client)),
            fast_connect_client: tokio::sync::OnceCell::new_with(Some(fast_connect_client)),
            signin_client: tokio::sync::OnceCell::new_with(Some(signin_client)),
            object_client: tokio::sync::OnceCell::new_with(Some(object_client)),
            ..TransportClients::empty(ClientProfile::ORDINARY)
        })
    }

    pub(in crate::ports) fn current_clients(&self) -> Arc<TransportClients> {
        let mut guard = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        #[cfg(test)]
        let now = self.now.unwrap_or_else(RealTimestamp::now);
        #[cfg(not(test))]
        let now = RealTimestamp::now();
        // 清醒状态下由 hyper 连接池按单调时钟淘汰超过 25s 的空闲连接，保留温 TLS 客户端；
        // 仅当系统休眠导致单调时钟滞后于挂钟（或挂钟大幅回拨）时才轮换整个客户端池。
        if let Some(last) = guard.last_activity.replace(now)
            && (now
                .sleep_gap_since(last)
                .is_none_or(|gap| gap > SLEEP_GAP_THRESHOLD)
                || (last.is_expired_at(now, POOL_IDLE_TIMEOUT)
                    && now.mono_elapsed_since(last) <= POOL_IDLE_TIMEOUT))
        {
            self.reset_connections();
        }
        let target = self.desired_generation.load(Ordering::Acquire);
        if guard.generation != target {
            guard.generation = target;
            guard.clients = Arc::new(TransportClients::empty(guard.clients.profile));
        }
        Arc::clone(&guard.clients)
    }

    fn retire_if_current(&self, failed: &Arc<TransportClients>) {
        let guard = self
            .state
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if Arc::ptr_eq(&guard.clients, failed) {
            // 同一代已有重置请求时，交给 current_clients 按需重建。
            let _ = self.desired_generation.compare_exchange(
                guard.generation,
                guard.generation.wrapping_add(1),
                Ordering::AcqRel,
                Ordering::Acquire,
            );
        }
    }

    fn retire_on_fault(
        &self,
        clients: &Arc<TransportClients>,
        connect: bool,
        reason: diagnostic::FailureReason,
    ) {
        use diagnostic::FailureReason::{
            BrokenPipe, ConnectionAborted, ConnectionReset, Timeout, UnexpectedEof,
        };
        if !connect
            && matches!(
                reason,
                UnexpectedEof | ConnectionReset | ConnectionAborted | BrokenPipe | Timeout
            )
        {
            self.retire_if_current(clients);
        }
    }

    async fn execute_school_request(
        &self,
        clients: &Arc<TransportClients>,
        use_fast_connect: bool,
        request: HttpRequest,
    ) -> Result<HttpResponse> {
        let client = if uses_single_attempt(request.method, &request.url) {
            clients.single_attempt_client(use_fast_connect).await?
        } else if use_fast_connect {
            clients.fast_connect_client().await?
        } else {
            clients.client().await?
        };
        let body_limit = response_body_limit(request.method, &request.url);
        execute_attempt(client, request, body_limit, Some((self, clients))).await
    }
}

/// 读取取消时丢弃整个 HTTP Future，包括连接、发送和响应体读取。已交付的业务写入独立收尾。
pub(crate) async fn execute_cancellable_read(
    request: impl Future<Output = Result<HttpResponse>>,
    cancelled: impl Future<Output = UbaaError>,
) -> Result<HttpResponse> {
    tokio::select! {
        biased;
        error = cancelled => Err(error),
        response = request => response,
    }
}

fn uses_single_attempt(method: HttpMethod, url: &str) -> bool {
    is_single_use_signin_request(url) || method != HttpMethod::Get
}

#[async_trait]
impl HttpTransport for ReqwestTransport {
    async fn download_stream(
        &self,
        request: HttpRequest,
        sink: &mut super::StreamSink,
    ) -> Result<HttpResponse> {
        use futures_util::TryStreamExt;
        let method = match request.method {
            HttpMethod::Get => reqwest::Method::GET,
            HttpMethod::Post => reqwest::Method::POST,
            _ => return Err(UbaaError::invalid_input("下载只支持 GET 或 POST")),
        };
        let clients = self.current_clients();
        let client = if uses_single_attempt(request.method, &request.url) {
            clients.signin_client().await?
        } else {
            clients.client().await?
        };
        let mut builder = client.request(method, request.url);
        for (name, value) in request.headers {
            builder = builder.header(name, value);
        }
        let response = builder.body(request.body).send().await.map_err(|error| {
            self.retire_on_fault(&clients, error.is_connect(), diagnostic::classify(&error));
            let err = transport_error(&error);
            if error.is_connect() {
                err.with_zero_byte_connect_failure()
            } else {
                err
            }
        })?;
        let mut head = HttpResponse {
            status: response.status().as_u16(),
            final_url: response.url().to_string(),
            headers: BTreeMap::new(),
            body: vec![],
        };
        for (name, value) in response.headers() {
            if let Ok(text) = value.to_str() {
                head.headers
                    .entry(name.to_string())
                    .or_default()
                    .push(text.to_owned());
            }
        }
        sink.receive(
            head,
            response.bytes_stream().map_err(|error| {
                self.retire_on_fault(&clients, error.is_connect(), diagnostic::classify(&error));
                transport_error(&error)
            }),
        )
        .await
    }
    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        let clients = self.current_clients();
        self.execute_school_request(&clients, true, request).await
    }
    async fn upload(
        &self,
        request: HttpRequest,
        body: Option<super::HttpFileRange>,
        observer: std::sync::Arc<dyn super::HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.upload_object(request, body, observer).await
    }
    async fn download_signed_bytes(
        &self,
        request: HttpRequest,
        limit: usize,
    ) -> Result<HttpResponse> {
        let clients = self.current_clients();
        execute_with_client(clients.object_client().await?, request, limit).await
    }
    async fn download(
        &self,
        request: HttpRequest,
        destination: std::fs::File,
        observer: std::sync::Arc<dyn super::HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.download_object(request, destination, observer).await
    }

    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let clients = self.current_clients();
        self.execute_school_request(&clients, false, request).await
    }

    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.execute_write_checked(request, &|| Ok(())).await
    }

    async fn execute_write_checked(
        &self,
        request: HttpRequest,
        permit: &super::WritePermit<'_>,
    ) -> Result<HttpResponse> {
        let clients = self.current_clients();
        let client = clients
            .single_attempt_client(crate::facade::operation_control::fast_connect())
            .await?;
        let body_limit = response_body_limit(request.method, &request.url);
        permit()?;
        execute_attempt(client, request, body_limit, Some((self, &clients))).await
    }

    fn reset_connections(&self) {
        self.desired_generation.fetch_add(1, Ordering::AcqRel);
    }
}

/// 使用调用方独立配置的客户端执行一次请求，沿用有界正文读取和安全诊断。
pub(crate) async fn execute_with_client(
    client: &reqwest::Client,
    request: HttpRequest,
    body_limit: usize,
) -> Result<HttpResponse> {
    execute_attempt(client, request, body_limit, None).await
}

type AttemptPool<'a> = (&'a ReqwestTransport, &'a Arc<TransportClients>);

fn attempt_error(
    pool: Option<AttemptPool<'_>>,
    stage: diagnostic::TransportStage,
    error: &reqwest::Error,
    elapsed: Duration,
) -> UbaaError {
    diagnostic::record_reqwest_failure(stage, error, elapsed);
    let reason = diagnostic::classify(error);
    if let Some((transport, clients)) = pool {
        transport.retire_on_fault(clients, error.is_connect(), reason);
    }
    transport_error(error).with_diagnostic(stage.as_str(), reason.as_str())
}

async fn execute_attempt(
    client: &reqwest::Client,
    request: HttpRequest,
    body_limit: usize,
    pool: Option<AttemptPool<'_>>,
) -> Result<HttpResponse> {
    let started = Instant::now();
    let method = match request.method {
        HttpMethod::Get => reqwest::Method::GET,
        HttpMethod::Post => reqwest::Method::POST,
        HttpMethod::Put => reqwest::Method::PUT,
        HttpMethod::Delete => reqwest::Method::DELETE,
    };
    tracing::debug!(target: "ubaa::transport", method = ?method, "HTTP 请求发送");
    let mut builder = client.request(method, &request.url);
    for (name, value) in request.headers {
        builder = builder.header(name, value);
    }
    if !request.body.is_empty() {
        builder = builder.body(request.body);
    }
    let mut response = builder.send().await.map_err(|error| {
        tracing::debug!(
            target: "ubaa::transport",
            timeout = error.is_timeout(),
            connect = error.is_connect(),
            "HTTP 请求发送失败"
        );
        let err = attempt_error(
            pool,
            diagnostic::TransportStage::Send,
            &error,
            started.elapsed(),
        );
        if error.is_connect() {
            err.with_zero_byte_connect_failure()
        } else {
            err
        }
    })?;
    let status = response.status().as_u16();
    let final_url = response.url().to_string();
    let mut headers = BTreeMap::<String, Vec<String>>::new();
    for (name, value) in response.headers() {
        if let Ok(value) = value.to_str() {
            headers
                .entry(name.as_str().to_string())
                .or_default()
                .push(value.to_string());
        }
    }
    let body = collect_attempt_body(&mut response, started, body_limit, pool).await?;
    tracing::debug!(
        target: "ubaa::transport",
        status = status,
        body_bytes = body.len(),
        elapsed = ?started.elapsed(),
        "HTTP 响应完成"
    );
    Ok(HttpResponse {
        status,
        final_url,
        headers,
        body,
    })
}

pub(crate) fn record_telemetry_rejection(status: u16, elapsed: std::time::Duration) {
    let reason = match status {
        400 => diagnostic::FailureReason::TelemetryInvalidPayload,
        413 => diagnostic::FailureReason::TelemetryPayloadTooLarge,
        _ => return,
    };
    diagnostic::record_known_failure(diagnostic::TransportStage::Receive, reason, elapsed);
}

fn response_body_limit(method: HttpMethod, request_url: &str) -> usize {
    if method == HttpMethod::Get {
        let direct_url = crate::connection::from_webvpn_url(request_url)
            .unwrap_or_else(|_| request_url.to_owned());
        if url::Url::parse(&direct_url).is_ok_and(|url| {
            url.host_str() == Some("print.lib.buaa.edu.cn")
                && url.path() == "/api/client/Scan/Download"
        }) {
            return 32 * 1024 * 1024;
        }
        if url::Url::parse(&direct_url).is_ok_and(|url| {
            url.host_str() == Some("judge.buaa.edu.cn")
                && url.path() == "/assignment/index.jsp"
                && url.query_pairs().any(|(key, value)| {
                    key == "assignID"
                        && !value.is_empty()
                        && value.bytes().all(|byte| byte.is_ascii_digit())
                })
        }) {
            return MAX_JUDGE_DETAIL_BODY_BYTES;
        }
    }
    MAX_RESPONSE_BODY_BYTES
}

async fn collect_response_body(
    response: &mut reqwest::Response,
    started: Instant,
    limit: usize,
) -> Result<Vec<u8>> {
    collect_attempt_body(response, started, limit, None).await
}

async fn collect_attempt_body(
    response: &mut reqwest::Response,
    started: Instant,
    limit: usize,
    pool: Option<AttemptPool<'_>>,
) -> Result<Vec<u8>> {
    let status = response.status().as_u16();
    if let Some(length) = response
        .content_length()
        .filter(|&length| length > limit as u64)
    {
        diagnostic::record_known_failure(
            diagnostic::TransportStage::Receive,
            diagnostic::FailureReason::ResponseTooLarge,
            started.elapsed(),
        );
        return Err(response_too_large(status, length));
    }

    let mut body = Vec::new();
    loop {
        let chunk = response.chunk().await.map_err(|error| {
            attempt_error(
                pool,
                diagnostic::TransportStage::Receive,
                &error,
                started.elapsed(),
            )
        })?;
        let Some(chunk) = chunk else {
            break;
        };
        if let Err(error) = append_bounded(&mut body, &chunk, limit, status) {
            diagnostic::record_known_failure(
                diagnostic::TransportStage::Receive,
                diagnostic::FailureReason::ResponseTooLarge,
                started.elapsed(),
            );
            return Err(error);
        }
    }
    Ok(body)
}

fn append_bounded(body: &mut Vec<u8>, chunk: &[u8], limit: usize, status: u16) -> Result<()> {
    let new_len = body.len() as u64 + chunk.len() as u64;
    if new_len > limit as u64 {
        return Err(response_too_large(status, new_len));
    }
    body.extend_from_slice(chunk);
    Ok(())
}

#[track_caller]
fn response_too_large(status: u16, bytes: u64) -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "上游响应体超过允许大小",
    )
    .with_diagnostic(
        "receive",
        diagnostic::FailureReason::ResponseTooLarge.as_str(),
    )
    .with_http_status(status)
    .with_response_bytes(bytes)
}

#[track_caller]
fn transport_error(error: &reqwest::Error) -> crate::error::UbaaError {
    if error.is_timeout() {
        return crate::error::UbaaError::new(
            crate::error::ErrorCode::Timeout,
            crate::error::ErrorKind::Network,
            true,
            "上游请求超时",
        );
    }
    crate::error::UbaaError::new(
        crate::error::ErrorCode::NetworkError,
        crate::error::ErrorKind::Network,
        true,
        "上游网络请求失败",
    )
}

#[cfg(test)]
#[path = "reqwest_transport_tests.rs"]
mod tests;

#[path = "reqwest_object.rs"]
mod object;

#[cfg(test)]
mod retirement_tests {
    use super::diagnostic::FailureReason::*;
    use super::*;

    #[test]
    fn only_active_connection_faults_retire_the_pool() {
        for reason in [
            UnexpectedEof,
            ConnectionReset,
            ConnectionAborted,
            BrokenPipe,
            Timeout,
        ] {
            let transport = ReqwestTransport::new();
            let clients = transport.current_clients();
            transport.retire_on_fault(&clients, true, reason);
            assert_eq!(transport.desired_generation.load(Ordering::Acquire), 0);
            transport.retire_on_fault(&clients, false, reason);
            assert!(!Arc::ptr_eq(&clients, &transport.current_clients()));
        }
        let transport = ReqwestTransport::new();
        let clients = transport.current_clients();
        for reason in [ConnectionRefused, Connect, Status, ResponseTooLarge, Decode] {
            transport.retire_on_fault(&clients, false, reason);
        }
        assert!(Arc::ptr_eq(&clients, &transport.current_clients()));
    }

    #[test]
    fn concurrent_and_late_failures_retire_only_one_generation() {
        let transport = ReqwestTransport::new();
        let clients = transport.current_clients();
        let barrier = std::sync::Barrier::new(10);
        std::thread::scope(|scope| {
            for _ in 0..10 {
                scope.spawn(|| {
                    barrier.wait();
                    transport.retire_if_current(&clients);
                });
            }
        });
        assert_eq!(transport.desired_generation.load(Ordering::Acquire), 1);
        let next = transport.current_clients();
        assert!(!Arc::ptr_eq(&clients, &next));
        transport.retire_if_current(&clients);
        assert_eq!(transport.desired_generation.load(Ordering::Acquire), 1);
        assert!(Arc::ptr_eq(&next, &transport.current_clients()));
    }

    #[tokio::test]
    async fn connect_error_keeps_pool() {
        let client = reqwest::Client::builder().no_proxy().build().unwrap();
        let transport =
            ReqwestTransport::from_clients(client.clone(), client.clone(), client.clone(), client);
        let clients = transport.current_clients();
        let error = transport
            .execute(HttpRequest::get("http://127.0.0.1:0/"))
            .await
            .unwrap_err();
        assert!(error.is_zero_byte_connect_failure());
        assert!(Arc::ptr_eq(&clients, &transport.current_clients()));
    }
}
