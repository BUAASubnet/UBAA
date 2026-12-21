use std::sync::{
    Arc,
    atomic::{AtomicU64, AtomicUsize, Ordering},
};

use async_trait::async_trait;

use super::ClientRuntime;
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::{FileSessionStore, StoredCookie};

#[derive(Clone, Default)]
struct NoopTransport;

#[async_trait]
impl HttpTransport for NoopTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        unreachable!("运行时所有权测试不应发出 HTTP 请求")
    }
}

#[derive(Clone)]
struct FailingTransport {
    calls: Arc<AtomicU64>,
}

#[async_trait]
impl HttpTransport for FailingTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::Relaxed);
        Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "fixture response collection failed",
        )
        .with_diagnostic("receive", "body_incomplete"))
    }
}

#[derive(Clone)]
struct InvalidCookieTransport {
    calls: Arc<AtomicU64>,
}

#[derive(Clone)]
struct OrderedTransport {
    sequence: Arc<AtomicUsize>,
}

#[async_trait]
impl HttpTransport for OrderedTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        assert_eq!(
            self.sequence
                .compare_exchange(1, 2, Ordering::SeqCst, Ordering::SeqCst),
            Ok(1),
            "pre-send guard 必须先于 transport 调用"
        );
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }
}

#[async_trait]
impl HttpTransport for InvalidCookieTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::Relaxed);
        let mut response = HttpResponse::new(200, request.url, b"{}".to_vec());
        response
            .headers
            .insert("Set-Cookie".to_owned(), vec!["invalid-cookie".to_owned()]);
        Ok(response)
    }
}

#[test]
fn 非幂等请求越过传输边界后的失败保留真实错误并标记已发送() {
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .expect("创建测试运行时");
    executor.block_on(async {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-runtime-write-boundary-{}-{}",
            std::process::id(),
            NEXT_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);

        let transport_calls = Arc::new(AtomicU64::new(0));
        let store = FileSessionStore::new(root.join("transport")).expect("创建传输测试存储");
        let mut runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            FailingTransport {
                calls: Arc::clone(&transport_calls),
            },
            store,
        )
        .expect("创建传输失败运行时");
        runtime.begin_non_idempotent_operation();
        let transport_error = runtime
            .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
            .await
            .expect_err("进入 transport 后失败必须保留真实网络错误");
        assert_eq!(transport_error.code, ErrorCode::UpstreamChanged);
        assert_ne!(transport_error.code, ErrorCode::OutcomeUnknown);
        assert_eq!(
            transport_error.diagnostic().stage.as_deref(),
            Some("receive")
        );
        assert_eq!(
            transport_error.diagnostic().reason.as_deref(),
            Some("body_incomplete")
        );
        assert_eq!(transport_calls.load(Ordering::Relaxed), 1);
        assert!(runtime.take_non_idempotent_boundary_crossed());
        assert!(!runtime.take_non_idempotent_boundary_crossed());
        runtime.ctx.non_idempotent_boundary_crossed = true;
        runtime.begin_non_idempotent_operation();
        assert!(
            !runtime.take_non_idempotent_boundary_crossed(),
            "上一操作的发送标记不得污染下一操作"
        );

        let cookie_calls = Arc::new(AtomicU64::new(0));
        let store = FileSessionStore::new(root.join("cookie")).expect("创建 Cookie 测试存储");
        let mut runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            InvalidCookieTransport {
                calls: Arc::clone(&cookie_calls),
            },
            store,
        )
        .expect("创建响应 Cookie 失败运行时");
        runtime.begin_non_idempotent_operation();
        let cookie_error = runtime
            .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
            .await
            .expect_err("收到响应后的 Cookie 失败应返回真实解析错误");
        assert_ne!(cookie_error.code, ErrorCode::OutcomeUnknown);
        assert_eq!(cookie_calls.load(Ordering::Relaxed), 1);
        assert!(runtime.take_non_idempotent_boundary_crossed());

        let _ = std::fs::remove_dir_all(root);
    });
}

#[test]
fn 非幂等请求发送前失败保留原错误且不调用传输() {
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .expect("创建测试运行时");
    executor.block_on(async {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-runtime-write-before-send-{}-{}",
            std::process::id(),
            NEXT_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);
        let calls = Arc::new(AtomicU64::new(0));
        let store = FileSessionStore::new(&root).expect("创建发送前测试存储");
        let mut runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            FailingTransport {
                calls: Arc::clone(&calls),
            },
            store,
        )
        .expect("创建发送前失败运行时");

        runtime.begin_non_idempotent_operation();
        let error = runtime
            .request_non_idempotent(HttpRequest::post("not-a-url", Vec::new()))
            .await
            .expect_err("无效 URL 必须在发送前拒绝");

        assert_ne!(error.code, ErrorCode::OutcomeUnknown);
        assert_eq!(calls.load(Ordering::Relaxed), 0);
        assert!(!runtime.take_non_idempotent_boundary_crossed());

        let revision_root = root.join("revision");
        let revision_store = FileSessionStore::new(&revision_root).expect("创建修订冲突测试存储");
        let mut revision_runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            FailingTransport {
                calls: Arc::clone(&calls),
            },
            revision_store.clone(),
        )
        .expect("创建修订冲突运行时");
        let revision = revision_store
            .load_dual_versioned()
            .expect("读取外部更新前修订")
            .revision;
        let mutation = revision_store
            .compare_exchange_dual(
                revision,
                Some(&crate::session::DualSessionSnapshot::new(
                    Some(crate::session::RouteSessionSnapshot {
                        cookies: Vec::new(),
                        authenticated_at: 1_000,
                        last_activity: 1_001,
                    }),
                    None,
                )),
            )
            .expect("外部更新测试会话");
        assert!(matches!(
            mutation,
            crate::session::DualSessionMutation::Applied { .. }
        ));
        revision_runtime.begin_non_idempotent_operation();

        let revision_error = revision_runtime
            .request_non_idempotent(HttpRequest::post("https://example.test/write", Vec::new()))
            .await
            .expect_err("发送前修订变化必须拒绝写请求");

        assert_eq!(
            (revision_error.code, revision_error.retryable),
            (ErrorCode::InternalError, true)
        );
        assert_eq!(calls.load(Ordering::Relaxed), 0);
        assert!(!revision_runtime.take_non_idempotent_boundary_crossed());
        let _ = std::fs::remove_dir_all(root);
    });
}

#[test]
fn 调用方_guard_在_transport_之前同步执行() {
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .expect("创建测试运行时");
    executor.block_on(async {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-runtime-pre-send-guard-{}-{}",
            std::process::id(),
            NEXT_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);

        let sequence = Arc::new(AtomicUsize::new(0));
        let mut ordered_runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            OrderedTransport {
                sequence: Arc::clone(&sequence),
            },
            FileSessionStore::new(root.join("ordered")).expect("创建顺序测试存储"),
        )
        .expect("创建顺序测试运行时");
        let guard_sequence = Arc::clone(&sequence);
        ordered_runtime
            .request_with_pre_send_check(HttpRequest::get("https://example.test/read"), move |_| {
                assert_eq!(
                    guard_sequence.compare_exchange(0, 1, Ordering::SeqCst, Ordering::SeqCst),
                    Ok(0)
                );
                Ok(())
            })
            .await
            .expect("guard 通过后应发送请求");
        assert_eq!(sequence.load(Ordering::SeqCst), 2);
        let _ = std::fs::remove_dir_all(root);
    });
}

#[test]
fn 调用方_guard_失败时零传输且不跨越非幂等边界() {
    let executor = tokio::runtime::Builder::new_current_thread()
        .enable_time()
        .build()
        .expect("创建测试运行时");
    executor.block_on(async {
        static NEXT_ID: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-runtime-pre-send-rejected-{}-{}",
            std::process::id(),
            NEXT_ID.fetch_add(1, Ordering::Relaxed)
        ));
        let _ = std::fs::remove_dir_all(&root);

        let calls = Arc::new(AtomicU64::new(0));
        let mut guarded_runtime = ClientRuntime::new(
            ConnectionMode::Direct,
            FailingTransport {
                calls: Arc::clone(&calls),
            },
            FileSessionStore::new(&root).expect("创建拒绝测试存储"),
        )
        .expect("创建拒绝测试运行时");
        let rejected = || {
            UbaaError::new(
                ErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "确定性 guard 拒绝",
            )
        };

        let read_error = guarded_runtime
            .request_with_pre_send_check(HttpRequest::get("https://example.test/read"), |_| {
                Err(rejected())
            })
            .await
            .expect_err("普通请求的 guard 失败必须阻止发送");
        assert_eq!(
            (
                read_error.code,
                read_error.kind,
                read_error.retryable,
                read_error.message.as_str()
            ),
            (
                ErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "确定性 guard 拒绝"
            )
        );
        assert_eq!(calls.load(Ordering::Relaxed), 0);

        guarded_runtime.begin_non_idempotent_operation();
        let write_error = guarded_runtime
            .request_non_idempotent_with_pre_send_check(
                HttpRequest::post("https://example.test/write", Vec::new()),
                |_| Err(rejected()),
            )
            .await
            .expect_err("非幂等请求的 guard 失败必须阻止发送");
        assert_eq!(
            (
                write_error.code,
                write_error.kind,
                write_error.retryable,
                write_error.message.as_str()
            ),
            (
                ErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "确定性 guard 拒绝"
            )
        );
        assert_eq!(calls.load(Ordering::Relaxed), 0);
        assert!(!guarded_runtime.take_non_idempotent_boundary_crossed());
        let _ = std::fs::remove_dir_all(root);
    });
}

#[test]
fn fork_shares_immutable_handles_and_feature_state_but_isolates_cookies() {
    static NEXT_ID: AtomicU64 = AtomicU64::new(0);
    let root = std::env::temp_dir().join(format!(
        "ubaa-runtime-fork-{}-{}",
        std::process::id(),
        NEXT_ID.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).expect("创建运行时测试存储");
    let mut parent =
        ClientRuntime::new(ConnectionMode::WebVpn, NoopTransport, store).expect("创建父运行时");
    parent.with_jar_write(|jar| {
        jar.replace(vec![
            StoredCookie::fixture("KEEP", "keep-value"),
            StoredCookie::fixture("DROP", "drop-value"),
        ]);
    });
    {
        let mut meta = parent.shared.meta.write().unwrap();
        meta.authenticated_at = Some(101);
        meta.last_activity = Some(202);
        meta.account_name = Some("account-safe".to_owned());
    }
    parent.shared.set_session_revision(303);
    parent.ctx.non_idempotent_boundary_crossed = true;
    parent.set_judge_selected_course(Some((
        parent.feature_state().judge.generation(),
        "12".into(),
    )));

    let mut child = parent.fork_for_readonly_with_cookie_filter(|cookie| cookie.name == "KEEP");
    assert!(
        parent.judge_selected_course().is_none(),
        "派生任务撤销父选课记忆"
    );
    assert!(
        child.judge_selected_course().is_none(),
        "子任务不能继承选课记忆"
    );
    assert!(Arc::ptr_eq(&parent.transport(), &child.transport()));
    assert!(Arc::ptr_eq(&parent.feature_state(), &child.feature_state()));
    assert_eq!(child.mode(), parent.mode());
    assert_eq!(
        child.shared.meta.read().unwrap().authenticated_at,
        parent.shared.meta.read().unwrap().authenticated_at
    );
    assert_eq!(
        child.shared.meta.read().unwrap().last_activity,
        parent.shared.meta.read().unwrap().last_activity
    );
    assert_eq!(child.account_name(), parent.account_name());
    assert_eq!(
        child.shared.current_session_revision(),
        parent.shared.current_session_revision()
    );
    assert!(!child.take_non_idempotent_boundary_crossed());
    assert!(parent.take_non_idempotent_boundary_crossed());
    assert_eq!(child.with_jar_read(|jar| jar.cookies().len()), 1);
    assert_eq!(
        child.with_jar_read(|jar| jar.cookies()[0].name.clone()),
        "KEEP"
    );

    child.with_jar_write(|jar| {
        jar.replace(vec![StoredCookie::fixture("CHILD", "child-value")]);
    });
    assert_eq!(parent.with_jar_read(|jar| jar.cookies().len()), 2);
    assert_eq!(
        parent.with_jar_read(|jar| jar.cookies()[0].name.clone()),
        "KEEP"
    );

    let other_store = FileSessionStore::new(&root).expect("创建独立运行时存储");
    let other = ClientRuntime::new(ConnectionMode::Direct, NoopTransport, other_store)
        .expect("创建独立运行时");
    assert!(!Arc::ptr_eq(
        &parent.feature_state(),
        &other.feature_state()
    ));

    let _ = std::fs::remove_dir_all(root);
}
