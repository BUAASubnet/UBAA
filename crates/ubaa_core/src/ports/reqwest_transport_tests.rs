use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, mpsc};
use std::time::{Duration, Instant, SystemTime};

use tracing::field::{Field, Visit};
use tracing::span::{Attributes, Id, Record};
use tracing::{Event, Metadata, Subscriber};

use super::{HttpRequest, HttpTransport, ReqwestTransport, append_bounded};
use crate::error::{ErrorCode, ErrorKind};
use crate::time::RealTimestamp;

#[derive(Debug)]
struct CapturedEvent {
    level: String,
    fields: BTreeMap<String, String>,
}

#[derive(Default)]
struct CapturingSubscriber {
    events: Arc<Mutex<Vec<CapturedEvent>>>,
    next_span_id: AtomicU64,
}

impl Subscriber for CapturingSubscriber {
    fn enabled(&self, metadata: &Metadata<'_>) -> bool {
        metadata.target() == "ubaa::transport"
    }

    fn new_span(&self, _attributes: &Attributes<'_>) -> Id {
        Id::from_u64(self.next_span_id.fetch_add(1, Ordering::Relaxed) + 1)
    }

    fn record(&self, _span: &Id, _values: &Record<'_>) {}

    fn record_follows_from(&self, _span: &Id, _follows: &Id) {}

    fn event(&self, event: &Event<'_>) {
        if event.metadata().target() != "ubaa::transport" {
            return;
        }
        let mut visitor = StringFieldVisitor::default();
        event.record(&mut visitor);
        self.events
            .lock()
            .expect("诊断事件锁不应中毒")
            .push(CapturedEvent {
                level: event.metadata().level().as_str().to_owned(),
                fields: visitor.fields,
            });
    }

    fn enter(&self, _span: &Id) {}

    fn exit(&self, _span: &Id) {}
}

#[derive(Default)]
struct StringFieldVisitor {
    fields: BTreeMap<String, String>,
}

impl Visit for StringFieldVisitor {
    fn record_u64(&mut self, field: &Field, value: u64) {
        self.fields
            .insert(field.name().to_owned(), value.to_string());
    }

    fn record_str(&mut self, field: &Field, value: &str) {
        self.fields
            .insert(field.name().to_owned(), value.to_owned());
    }

    fn record_debug(&mut self, field: &Field, value: &dyn std::fmt::Debug) {
        self.fields
            .insert(field.name().to_owned(), format!("{value:?}"));
    }
}

fn runtime() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
}

fn direct_test_transport() -> ReqwestTransport {
    ReqwestTransport::from_clients(
        reqwest::Client::builder()
            .no_proxy()
            .build()
            .expect("测试客户端应可构造"),
        reqwest::Client::builder().no_proxy().build().unwrap(),
        reqwest::Client::builder().no_proxy().build().unwrap(),
        reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .gzip(false)
            .build()
            .unwrap(),
    )
}

fn capture_events<T>(run: impl FnOnce() -> T) -> (T, Vec<CapturedEvent>) {
    // tracing-core 0.1.36 的单 Dispatch 快路径会用首次触发记录点的线程
    // 判断 interest。并行测试的无订阅者线程可能因此把新记录点缓存为 never。
    // 保留一个不安装的 Dispatch，让整个捕获作用域使用已注册订阅者列表。
    // 上游缺陷：https://github.com/tokio-rs/tracing/issues/3611
    let _dispatcher_guard = tracing::Dispatch::new(tracing::subscriber::NoSubscriber::default());
    let subscriber = CapturingSubscriber::default();
    let events = Arc::clone(&subscriber.events);
    let result = tracing::subscriber::with_default(subscriber, run);
    let events = Arc::try_unwrap(events)
        .unwrap_or_else(|_| panic!("诊断事件不应再有其它持有者"))
        .into_inner()
        .expect("诊断事件锁不应中毒");
    (result, events)
}

fn serve_once(
    expected_body_len: usize,
    response: Vec<u8>,
) -> (
    SocketAddr,
    mpsc::Receiver<Vec<u8>>,
    std::thread::JoinHandle<()>,
) {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let (request_sender, request_receiver) = mpsc::channel();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut request = Vec::new();
        let mut buffer = [0_u8; 4096];
        loop {
            let read = stream.read(&mut buffer).unwrap();
            if read == 0 {
                break;
            }
            request.extend_from_slice(&buffer[..read]);
            let header_end = request
                .windows(4)
                .position(|window| window == b"\r\n\r\n")
                .map(|position| position + 4);
            if header_end.is_some_and(|end| request.len() >= end + expected_body_len) {
                break;
            }
        }
        request_sender.send(request).unwrap();
        stream.write_all(&response).unwrap();
    });
    (address, request_receiver, server)
}

fn event_for_stage<'a>(events: &'a [CapturedEvent], stage: &str) -> &'a CapturedEvent {
    events
        .iter()
        .find(|event| {
            event
                .fields
                .get("stage")
                .is_some_and(|value| value == stage)
        })
        .unwrap_or_else(|| panic!("应捕获 {stage} 阶段诊断事件，实际为 {events:?}"))
}

#[test]
fn 只读流式传输保留重定向和空正文请求头() {
    let (address, requests, server) = serve_once(
        0,
        b"HTTP/1.1 302 Found\r\nLocation: /next\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            .to_vec(),
    );
    let root = ubaa_test_support::test_temp_dir("spoc_reqwest").unwrap();
    let dest = root.join("chosen");
    let mut sink = crate::ports::StreamSink::new(&dest, 32).unwrap();
    let head = runtime()
        .block_on(
            ReqwestTransport::new().download_stream(
                HttpRequest::post(format!("http://{address}/file?id=fixture"), vec![])
                    .with_header("RoleCode", "01"),
                &mut sink,
            ),
        )
        .unwrap();
    assert_eq!(head.status, 302);
    assert_eq!(head.header_first("Location"), Some("/next"));
    assert!(!dest.exists());
    let wire = String::from_utf8(requests.recv().unwrap())
        .unwrap()
        .to_ascii_lowercase();
    assert!(wire.starts_with("post /file?id=fixture http/1.1\r\n"));
    assert!(wire.contains("rolecode: 01\r\n"));
    server.join().unwrap();
}

#[test]
fn capture_keeps_diagnostics_first_registered_without_subscriber() {
    const CHILD: &str = "UBAA_TRANSPORT_CAPTURE_CHILD";
    if std::env::var_os(CHILD).is_none() {
        // 独立进程保证记录点尚未注册，也没有其它测试留下的 Dispatch。
        let output = std::process::Command::new(std::env::current_exe().unwrap())
            .args([
                "--exact",
                "ports::reqwest_transport::tests::capture_keeps_diagnostics_first_registered_without_subscriber",
                "--nocapture",
            ])
            .env(CHILD, "1")
            .output()
            .unwrap();
        assert!(
            output.status.success(),
            "独立进程的诊断捕获失败：\n{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr),
        );
        return;
    }

    let record = || {
        super::diagnostic::record_known_failure(
            super::diagnostic::TransportStage::Receive,
            super::diagnostic::FailureReason::UnexpectedEof,
            std::time::Duration::ZERO,
        );
    };
    let ((), events) = capture_events(|| {
        // 捕获作用域已生效，但首次诊断发生在没有订阅者的线程上。
        std::thread::spawn(record).join().unwrap();
        record();
    });
    assert_eq!(events.len(), 1, "只应捕获当前线程的诊断：{events:?}");
    assert_eq!(
        event_for_stage(&events, "receive")
            .fields
            .get("reason")
            .map(String::as_str),
        Some("unexpected_eof"),
    );
}

#[test]
fn bounded_append_accepts_exact_limit_and_rejects_without_copying() {
    let mut body = vec![1, 2];
    append_bounded(&mut body, &[3, 4], 4, 200).expect("exact limit is valid");
    assert_eq!(body, [1, 2, 3, 4]);

    let before = body.clone();
    let error = append_bounded(&mut body, &[5], 4, 200).expect_err("one byte over limit fails");
    assert_eq!(error.message, "上游响应体超过允许大小");
    assert_eq!(body, before, "rejected chunk must not be appended");
}

#[test]
fn bounded_append_rejects_length_overflow() {
    let mut body = Vec::new();
    let error = append_bounded(&mut body, &[0; 4], 3, 503).expect_err("over-limit chunk fails");
    assert_eq!(error.diagnostic().stage.as_deref(), Some("receive"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("response_too_large")
    );
    assert_eq!(error.diagnostic().status, Some(503));
    assert_eq!(error.diagnostic().response_bytes, Some(4));
    assert_eq!(error.message, "上游响应体超过允许大小");
}

#[test]
fn reqwest_transport_rejects_oversized_chunked_response() {
    const LIMIT: usize = 8 * 1024 * 1024;
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        let mut request = [0_u8; 4096];
        let _ = stream.read(&mut request);
        stream
            .write_all(
                b"HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\nConnection: close\r\n\r\n",
            )
            .unwrap();
        let chunk = vec![b'x'; 64 * 1024];
        let mut remaining = LIMIT + 1;
        while remaining > 0 {
            let length = remaining.min(chunk.len());
            if write!(stream, "{length:X}\r\n")
                .and_then(|()| stream.write_all(&chunk[..length]))
                .and_then(|()| stream.write_all(b"\r\n"))
                .is_err()
            {
                return;
            }
            remaining -= length;
        }
        let _ = stream.write_all(b"0\r\n\r\n");
    });
    let transport = ReqwestTransport::new();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let error = runtime
        .block_on(transport.execute(HttpRequest::get(format!("http://{address}/oversized"))))
        .expect_err("an oversized streamed response must be rejected");

    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(error.kind, ErrorKind::Upstream);
    assert!(!error.retryable);
    assert_eq!(error.message, "上游响应体超过允许大小");
    assert_eq!(error.diagnostic().stage.as_deref(), Some("receive"));
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("response_too_large")
    );
    assert_eq!(error.diagnostic().status, Some(200));
    assert_eq!(error.diagnostic().response_bytes, Some(LIMIT as u64 + 1));
    server.join().unwrap();
}

#[test]
fn reqwest_transport_preserves_get_response_contract() {
    let (address, request_receiver, server) = serve_once(
        0,
        b"HTTP/1.1 207 Multi-Status\r\nContent-Length: 7\r\nX-Result: first\r\nX-Result: second\r\nConnection: close\r\n\r\nget-ok!".to_vec(),
    );
    let url = format!("http://{address}/read?mode=local");
    let response = runtime()
        .block_on(
            direct_test_transport()
                .execute(HttpRequest::get(url.clone()).with_header("X-Contract", "get-value")),
        )
        .unwrap();

    assert_eq!(response.status, 207);
    assert_eq!(response.final_url, url);
    assert_eq!(response.body, b"get-ok!");
    assert_eq!(
        response.headers.get("x-result"),
        Some(&vec!["first".to_owned(), "second".to_owned()])
    );
    let request = String::from_utf8(request_receiver.recv().unwrap()).unwrap();
    assert!(request.starts_with("GET /read?mode=local HTTP/1.1\r\n"));
    assert!(
        request
            .to_ascii_lowercase()
            .contains("x-contract: get-value\r\n")
    );
    server.join().unwrap();
}

#[test]
fn reqwest_transport_preserves_post_request_and_response_contract() {
    let body = b"alpha=1&beta=two".to_vec();
    let (address, request_receiver, server) = serve_once(
        body.len(),
        b"HTTP/1.1 201 Created\r\nContent-Length: 8\r\nConnection: close\r\n\r\npost-ok!".to_vec(),
    );
    let url = format!("http://{address}/submit");
    let response = runtime()
        .block_on(
            direct_test_transport().execute(
                HttpRequest::post(url.clone(), body.clone())
                    .with_header("Content-Type", "application/x-www-form-urlencoded"),
            ),
        )
        .unwrap();

    assert_eq!(response.status, 201);
    assert_eq!(response.final_url, url);
    assert_eq!(response.body, b"post-ok!");
    let request = request_receiver.recv().unwrap();
    let header_end = request
        .windows(4)
        .position(|window| window == b"\r\n\r\n")
        .map(|position| position + 4)
        .unwrap();
    let headers = String::from_utf8(request[..header_end].to_vec()).unwrap();
    assert!(headers.starts_with("POST /submit HTTP/1.1\r\n"));
    assert!(
        headers
            .to_ascii_lowercase()
            .contains("content-type: application/x-www-form-urlencoded\r\n")
    );
    assert_eq!(&request[header_end..], body);
    server.join().unwrap();
}

#[test]
fn send_failure_emits_redacted_diagnostic_and_preserves_public_error() {
    let request = HttpRequest::post(
        "http://127.0.0.1:0/private-path?token=query-secret",
        b"password=body-secret".to_vec(),
    )
    .with_header("Authorization", "Bearer header-secret");

    let ((error, _runtime), events) = capture_events(|| {
        let runtime = runtime();
        let error = runtime
            .block_on(direct_test_transport().execute(request))
            .expect_err("断开的本地端口必须连接失败");
        (error, runtime)
    });

    assert_eq!(error.code, ErrorCode::NetworkError);
    assert_eq!(error.kind, ErrorKind::Network);
    assert!(error.retryable);
    assert_eq!(error.message, "上游网络请求失败");
    let event = event_for_stage(&events, "send");
    assert_eq!(event.level, "DEBUG");
    assert_eq!(event.fields.len(), 4);
    assert_eq!(
        event.fields.get("message").map(String::as_str),
        Some("HTTP 传输失败")
    );
    assert!(matches!(
        event.fields.get("reason").map(String::as_str),
        Some("connection_refused" | "address_unavailable")
    ));
    assert!(event.fields.contains_key("elapsed_ms"));
    let rendered = format!("{events:?}");
    for forbidden in [
        "http://",
        "private-path",
        "query-secret",
        "body-secret",
        "header-secret",
        "Authorization",
    ] {
        assert!(!rendered.contains(forbidden), "诊断泄露了 {forbidden}");
    }
}

#[test]
fn receive_failure_emits_stage_without_raw_response() {
    let (address, _request_receiver, server) = serve_once(
        0,
        b"HTTP/1.1 200 OK\r\nContent-Length: 12\r\nConnection: close\r\n\r\nsecret".to_vec(),
    );

    let ((error, _runtime), events) = capture_events(|| {
        let runtime = runtime();
        let error = runtime
            .block_on(
                direct_test_transport()
                    .execute(HttpRequest::get(format!("http://{address}/truncated"))),
            )
            .expect_err("截断响应必须读取失败");
        (error, runtime)
    });

    assert_eq!(error.code, ErrorCode::NetworkError);
    assert_eq!(error.kind, ErrorKind::Network);
    assert!(error.retryable);
    assert_eq!(error.message, "上游网络请求失败");
    let event = event_for_stage(&events, "receive");
    assert!(matches!(
        event.fields.get("reason").map(String::as_str),
        Some("unexpected_eof" | "body")
    ));
    assert!(event.fields.contains_key("elapsed_ms"));
    assert!(!format!("{events:?}").contains("secret"));
    server.join().unwrap();
}

#[tokio::test]
async fn 休眠后按需换池且在途请求仍持有原客户端() {
    let mut transport = ReqwestTransport::new();
    let mono = Instant::now();
    let wall = SystemTime::now();
    transport.now = Some(RealTimestamp::from_parts(mono, wall));
    let active = transport.current_clients();
    let client = active.client().await.unwrap();

    transport.now = Some(RealTimestamp::from_parts(
        mono + Duration::from_millis(100),
        wall + Duration::from_mins(1),
    ));
    let fresh = transport.current_clients();
    assert!(!Arc::ptr_eq(&active, &fresh));
    assert!(Arc::ptr_eq(&fresh, &transport.current_clients()));
    assert_eq!(fresh.build_count(), 0);
    assert!(std::ptr::eq(client, active.client().await.unwrap()));
}

#[test]
fn 清醒空闲保留温客户端而短休眠跨过二十五秒边界触发换池() {
    let mut transport = ReqwestTransport::new();
    let mono = Instant::now();
    let wall = SystemTime::now();
    transport.now = Some(RealTimestamp::from_parts(mono, wall));
    let initial = transport.current_clients();

    // 清醒停顿 26s：hyper-util 自身的单调 pool_idle_timeout(25s) 已负责淘汰空闲连接，不重复销毁 TLS 校验器。
    transport.now = Some(RealTimestamp::from_parts(
        mono + Duration::from_secs(26),
        wall + Duration::from_secs(26),
    ));
    let awake = transport.current_clients();
    assert!(Arc::ptr_eq(&initial, &awake));

    // 短休眠 4s（未达 5s 休眠阈值）但挂钟推进 26s 而单调时钟仅推进 22s（hyper 尚未淘汰）：必须换池。
    transport.now = Some(RealTimestamp::from_parts(
        mono + Duration::from_secs(48),
        wall + Duration::from_secs(52),
    ));
    let rotated = transport.current_clients();
    assert!(!Arc::ptr_eq(&awake, &rotated));
}

#[test]
fn 短时间内休眠差超过五秒或系统时间大幅回拨都换池() {
    let mut transport = ReqwestTransport::new();
    let mono = Instant::now();
    let wall = SystemTime::now();
    let mut at = |seconds| {
        transport.now = Some(RealTimestamp::from_parts(
            mono,
            wall + Duration::from_secs(seconds),
        ));
        transport.current_clients()
    };
    let initial = at(0);
    assert!(Arc::ptr_eq(&initial, &at(5)));
    let rotated = at(11);
    assert!(!Arc::ptr_eq(&initial, &rotated));
    assert!(!Arc::ptr_eq(&rotated, &at(5)));
}

#[tokio::test]
async fn ibuaa换池前后按需构建短超时客户端() {
    let transport = ReqwestTransport::for_ibuaa();
    for _ in 0..2 {
        let clients = transport.current_clients();
        assert_eq!(clients.build_count(), 0);
        assert_eq!(clients.profile, super::ClientProfile::IBUAA);
        clients.signin_client().await.unwrap();
        assert_eq!(clients.build_count(), 1);
        transport.reset_connections();
    }
}

#[test]
fn 前台恢复仅在换网或后台满十秒时重置连接池() {
    use crate::facade::{NetworkState, UbaaClient, testing::TestProbe};
    use crate::session::EncryptedFileSessionStore;

    let directory = ubaa_test_support::test_temp_dir("foreground_resume").unwrap();
    let direct = ReqwestTransport::new();
    let vpn = ReqwestTransport::new();
    let client = UbaaClient::with_routing(
        direct.clone(),
        vpn.clone(),
        EncryptedFileSessionStore::fixture(&directory).unwrap(),
        None,
        TestProbe::Fixed(NetworkState::Campus),
    )
    .unwrap();
    for (duration, changed, reset) in [
        (Duration::from_millis(9999), false, false),
        (Duration::from_secs(10), false, true),
        (Duration::from_secs(11), false, true),
        (Duration::ZERO, true, true),
    ] {
        let before = [direct.current_clients(), vpn.current_clients()];
        client.on_foreground_resumed(duration, changed);
        for (old, new) in before
            .iter()
            .zip([direct.current_clients(), vpn.current_clients()])
        {
            assert_eq!(!Arc::ptr_eq(old, &new), reset);
        }
    }
}

#[test]
fn reset_connections_lazily_rotates_and_coalesces_client_pools() {
    let transport = direct_test_transport();
    let initial = transport.current_clients();
    let same = transport.current_clients();
    assert!(Arc::ptr_eq(&initial, &same));

    transport.reset_connections();
    transport.reset_connections();
    let rotated = transport.current_clients();
    assert!(!Arc::ptr_eq(&initial, &rotated));

    let stable = transport.current_clients();
    assert!(Arc::ptr_eq(&rotated, &stable));
}

#[test]
fn new_and_reset_connections_do_not_eagerly_build_tls_clients() {
    let transport = ReqwestTransport::new();
    let initial = transport.current_clients();
    assert_eq!(
        initial.build_count(),
        0,
        "ReqwestTransport::new must not eagerly construct TLS clients"
    );
    transport.reset_connections();
    let rotated = transport.current_clients();
    assert_eq!(
        rotated.build_count(),
        0,
        "reset_connections must not eagerly construct all 4 TLS clients"
    );
    runtime().block_on(async {
        let _ = rotated.client().await.unwrap();
        let _ = rotated.client().await.unwrap();
    });
    assert_eq!(
        rotated.build_count(),
        1,
        "using ordinary client slot must construct only 1 TLS client"
    );
}

#[test]
fn non_get_requests_use_single_attempt_client_and_do_not_retry_on_closed_keepalive() {
    use super::super::HttpMethod;
    assert!(super::uses_single_attempt(
        HttpMethod::Post,
        "https://byxt.buaa.edu.cn/select"
    ));
    assert!(super::uses_single_attempt(
        HttpMethod::Put,
        "https://bhpan.buaa.edu.cn/upload"
    ));
    assert!(super::uses_single_attempt(
        HttpMethod::Delete,
        "https://cgyy.buaa.edu.cn/cancel"
    ));
    assert!(!super::uses_single_attempt(
        HttpMethod::Get,
        "https://byxt.buaa.edu.cn/courses"
    ));

    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let address = listener.local_addr().unwrap();
    let accept_count = Arc::new(AtomicU64::new(0));
    let accepted = Arc::clone(&accept_count);
    let server = std::thread::spawn(move || {
        // 第一个连接处理一次 POST /warm 后，等待同一池内复用的第二次请求到达并立即断开。
        let (mut stream, _) = listener.accept().unwrap();
        let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(2)));
        accepted.fetch_add(1, Ordering::SeqCst);
        let mut buf = [0u8; 1024];
        let _ = stream.read(&mut buf);
        let _ = stream.write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok");
        let _ = stream.flush();
        let _ = stream.read(&mut buf);
        drop(stream);
        // 若底层重发 POST，则会建立第二条 TCP 连接；短等待看是否发生。
        let _ = listener.set_nonblocking(true);
        std::thread::sleep(std::time::Duration::from_millis(120));
        if listener.accept().is_ok() {
            accepted.fetch_add(1, Ordering::SeqCst);
        }
    });

    let no_proxy_client = |single_attempt: bool| {
        let mut builder = reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none());
        if single_attempt {
            builder = builder.retry(reqwest::retry::never());
        }
        builder.build().unwrap()
    };
    let transport = ReqwestTransport::from_clients(
        no_proxy_client(false),
        no_proxy_client(false),
        no_proxy_client(true),
        no_proxy_client(true),
    );
    let rt = runtime();
    rt.block_on(async {
        let warm = transport
            .execute(HttpRequest::post(
                format!("http://{address}/warm"),
                b"w=1".to_vec(),
            ))
            .await
            .unwrap();
        assert_eq!(warm.status, 200);
        let err = transport
            .execute(HttpRequest::post(
                format!("http://{address}/write"),
                b"x=1".to_vec(),
            ))
            .await
            .expect_err("POST 在复用连接被对端关闭时不能自动重发");
        assert_eq!(err.code, ErrorCode::NetworkError);
    });
    server.join().unwrap();
    assert_eq!(
        accept_count.load(Ordering::SeqCst),
        1,
        "POST 不得重连发送第二次请求"
    );
}

#[test]
fn zero_byte_connect_failure_only_for_unreached_peer_not_midstream_drop() {
    let unused_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let refused_addr = unused_listener.local_addr().unwrap();
    drop(unused_listener);

    let midstream_listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let midstream_addr = midstream_listener.local_addr().unwrap();
    let server = std::thread::spawn(move || {
        let (mut stream, _) = midstream_listener.accept().unwrap();
        let _ = stream.set_read_timeout(Some(std::time::Duration::from_secs(2)));
        let mut buf = [0u8; 512];
        let n = stream.read(&mut buf).unwrap();
        assert!(n > 0, "midstream drop 场景必须先收到请求字节再断开");
        drop(stream);
    });

    let no_proxy_client = || {
        reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .build()
            .unwrap()
    };
    let transport = ReqwestTransport::from_clients(
        no_proxy_client(),
        no_proxy_client(),
        no_proxy_client(),
        no_proxy_client(),
    );

    let rt = runtime();
    rt.block_on(async {
        let refused_err = transport
            .execute_with_fast_connect(HttpRequest::get(format!("http://{refused_addr}/probe")))
            .await
            .expect_err("未监听端口必须返回连接错误");
        assert_eq!(refused_err.code, ErrorCode::NetworkError);
        assert!(
            refused_err.is_zero_byte_connect_failure(),
            "TCP 未建连失败必须标记为 zero_byte_connect_failure: {refused_err:?}"
        );

        let midstream_err = transport
            .execute(HttpRequest::get(format!(
                "http://{midstream_addr}/midstream"
            )))
            .await
            .expect_err("建连并发送请求后对端直接断流必须返回网络错误");
        assert_eq!(midstream_err.code, ErrorCode::NetworkError);
        assert!(
            !midstream_err.is_zero_byte_connect_failure(),
            "TCP 已发字节后的断流严禁标记为 zero_byte_connect_failure: {midstream_err:?}"
        );
    });
    server.join().unwrap();
}

#[test]
fn redirect_policy_none_returns_302_without_following_location() {
    let listener = TcpListener::bind("127.0.0.1:0").unwrap();
    let addr = listener.local_addr().unwrap();
    let accepted = Arc::new(AtomicU64::new(0));
    let accepted_count = Arc::clone(&accepted);
    let server = std::thread::spawn(move || {
        let (mut stream, _) = listener.accept().unwrap();
        accepted_count.fetch_add(1, Ordering::SeqCst);
        let mut buf = [0u8; 1024];
        let _ = stream.read(&mut buf);
        stream
            .write_all(
                b"HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:1/never-follow\r\nContent-Length: 0\r\n\r\n",
            )
            .unwrap();
    });

    let client = reqwest::Client::builder()
        .no_proxy()
        .redirect(reqwest::redirect::Policy::none())
        .build()
        .unwrap();
    let transport =
        ReqwestTransport::from_clients(client.clone(), client.clone(), client.clone(), client);
    let rt = runtime();
    let resp = rt
        .block_on(transport.execute(HttpRequest::get(format!("http://{addr}/judge"))))
        .expect("302 应作为普通响应直接返回而不跟随 Location");
    server.join().unwrap();
    assert_eq!(resp.status, 302);
    assert_eq!(
        resp.headers
            .get("location")
            .and_then(|values| values.first())
            .map(String::as_str),
        Some("http://127.0.0.1:1/never-follow")
    );
    assert_eq!(accepted.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn 快速写通道为非幂等请求选用短建连单发客户端() {
    let transport = ReqwestTransport::new();
    let (address, requests, server) = serve_once(
        0,
        b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".to_vec(),
    );
    let result = crate::facade::operation_control::with_fast_connect(
        true,
        transport.execute_write(HttpRequest::get(format!("http://{address}/test"))),
    )
    .await;
    assert_eq!(result.unwrap().status, 200);
    assert!(requests.recv().is_ok());
    server.join().unwrap();
    assert!(
        transport
            .current_clients()
            .fast_single_attempt_client
            .initialized()
    );
    assert!(!transport.current_clients().signin_client.initialized());
}
