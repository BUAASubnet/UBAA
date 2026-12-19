use super::ClientRuntime;
use crate::domain::ConnectionMode;
use crate::error::Result;
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;
use async_trait::async_trait;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicU64, Ordering},
};
#[derive(Clone)]
struct NoopTransport;
#[async_trait]
impl HttpTransport for NoopTransport {
    async fn execute(&self, _: HttpRequest) -> Result<HttpResponse> {
        panic!("此断言不得发送请求")
    }
}

#[derive(Clone)]
struct SharedRevokingTransport {
    root: std::path::PathBuf,
    calls: Arc<AtomicU64>,
}
#[async_trait]
impl HttpTransport for SharedRevokingTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        // 首次 poll 模拟交给传输层。发送已交付后，撤销方应能取得材料锁。
        tokio::task::yield_now().await;
        let lock = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(self.root.join("materials.lock"))
            .unwrap();
        assert!(lock.try_lock().is_ok(), "网络期间不得持有材料锁");
        std::fs::write(self.root.join("account-generation.v1"), "UBAA1:2").unwrap();
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }
}
#[tokio::test]
async fn 共享身份在发送后撤销保留结果未知且旧资格不可再次发送() {
    let root = std::env::temp_dir().join(format!("ubaa-shared-write-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let calls = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        SharedRevokingTransport {
            root: root.clone(),
            calls: calls.clone(),
        },
        FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    *runtime.shared.shared_account.write().unwrap() =
        Some(crate::facade::SharedAccountGuard::new(&root, 1).unwrap());
    runtime.begin_non_idempotent_operation();
    let first = runtime
        .request_non_idempotent(HttpRequest::get("https://synthetic.invalid/write"))
        .await
        .unwrap_err();
    assert!(first.is_shared_account_conflict());
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    runtime.begin_non_idempotent_operation();
    let second = runtime
        .request_non_idempotent(HttpRequest::get("https://synthetic.invalid/write"))
        .await
        .unwrap_err();
    assert!(second.is_shared_account_conflict());
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}

#[derive(Clone)]
struct ClosingTransport {
    closed: Arc<AtomicBool>,
    calls: Arc<AtomicU64>,
}
#[async_trait]
impl HttpTransport for ClosingTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        self.closed.store(true, Ordering::SeqCst);
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }
}
#[tokio::test]
async fn 普通关闭只撤销本进程发送资格并区分发送前后终态() {
    let root = std::env::temp_dir().join(format!("ubaa-close-write-{}", uuid::Uuid::new_v4()));
    let calls = Arc::new(AtomicU64::new(0));
    let closed = Arc::new(AtomicBool::new(false));
    let store = FileSessionStore::new(&root).unwrap();
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        ClosingTransport {
            closed: closed.clone(),
            calls: calls.clone(),
        },
        store.clone(),
    )
    .unwrap();
    *runtime.shared.consumer_closed.write().unwrap() = closed.clone();
    runtime.begin_non_idempotent_operation();
    let error = runtime
        .request_non_idempotent(HttpRequest::get("https://synthetic.invalid/write"))
        .await
        .unwrap_err();
    assert!(error.is_client_closed());
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    runtime.begin_non_idempotent_operation();
    assert!(
        runtime
            .request_non_idempotent(HttpRequest::get("https://synthetic.invalid/write"))
            .await
            .unwrap_err()
            .is_client_closed()
    );
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    let other = ClientRuntime::new(ConnectionMode::Direct, NoopTransport, store).unwrap();
    assert!(other.ensure_session_revision().is_ok());
    drop((runtime, other));
    std::fs::remove_dir_all(root).unwrap();
}

#[derive(Clone)]
struct CountingTransport(Arc<AtomicU64>);
#[async_trait]
impl HttpTransport for CountingTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }
}

async fn waiting_stop(stop: &'static str) {
    let root = crate::test_tmp::test_temp_dir("ubaa_core_internal_runtime_shared").unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let closed = Arc::new(AtomicBool::new(false));
    let calls = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        CountingTransport(calls.clone()),
        FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    *runtime.shared.consumer_closed.write().unwrap() = closed.clone();
    let control = crate::domain::RequiredRecoveryControl::new(if stop == "写入期限" {
        std::time::Duration::ZERO
    } else {
        std::time::Duration::from_secs(30)
    })
    .unwrap();
    if stop == "写入取消" || stop == "写入期限" {
        runtime.set_required_recovery_scope(Some(control.clone()));
    }
    let (start, started) = std::sync::mpsc::sync_channel(0);
    let (locked, wait_locked) = std::sync::mpsc::sync_channel(0);
    let (release, wait_release) = std::sync::mpsc::sync_channel(0);
    let lock_path = root.join("materials.lock");
    let worker = std::thread::spawn(move || {
        started.recv().unwrap();
        let lock = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(lock_path)
            .unwrap();
        lock.lock().unwrap();
        locked.send(()).unwrap();
        wait_release.recv().unwrap();
        drop(lock);
    });
    let mut scope = crate::facade::SharedAccountGuard::new(&root, 1).unwrap();
    let observed = Arc::new(AtomicBool::new(false));
    let hook_observed = observed.clone();
    scope.wait_hook = Some(Arc::new(move || {
        if !hook_observed.swap(true, Ordering::SeqCst) {
            if stop == "写入取消" {
                control.cancel();
            } else if stop != "写入期限" {
                closed.store(true, Ordering::SeqCst);
            }
            release.send(()).unwrap();
        }
    }));
    *runtime.shared.shared_account.write().unwrap() = Some(scope);
    runtime.begin_non_idempotent_operation();
    let result = if stop == "读取关闭" {
        start.send(()).unwrap();
        wait_locked.recv().unwrap();
        runtime
            .request(HttpRequest::get("https://synthetic.invalid/read"))
            .await
    } else {
        let before_permit = std::sync::Once::new();
        let wait_locked = std::sync::Mutex::new(wait_locked);
        runtime
            .request_non_idempotent_with_pre_send_check(
                HttpRequest::post("https://synthetic.invalid/write", vec![]),
                |_| {
                    before_permit.call_once(|| {
                        start.send(()).unwrap();
                        wait_locked.lock().unwrap().recv().unwrap();
                    });
                    Ok(())
                },
            )
            .await
    };
    worker.join().unwrap();
    let sends = calls.load(Ordering::SeqCst);
    let crossed = runtime.take_non_idempotent_boundary_crossed();
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
    assert!(
        observed.load(Ordering::SeqCst),
        "必须实际等待材料锁：{stop}"
    );
    assert_eq!(sends, 0, "等待中已停止的请求不得发送：{stop}");
    assert!(result.is_err(), "停止应返回错误：{stop}");
    assert!(!crossed, "停止不能标记为已经发送：{stop}");
}

#[tokio::test]
async fn 材料锁等待后读取关闭不得跨过发送边界() {
    waiting_stop("读取关闭").await;
}

#[tokio::test]
async fn 材料锁等待后写入关闭不得跨过发送边界() {
    waiting_stop("写入关闭").await;
}

#[tokio::test]
async fn 材料锁等待后写入取消不得跨过发送边界() {
    waiting_stop("写入取消").await;
}

#[tokio::test]
async fn 材料锁等待后写入期限不得跨过发送边界() {
    waiting_stop("写入期限").await;
}

#[tokio::test]
async fn single_http_request_does_not_double_acquire_shared_account_guard() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-shared-acquire-count-{}",
        uuid::Uuid::new_v4()
    ));
    std::fs::create_dir_all(&root).unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let calls = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        CountingTransport(calls.clone()),
        FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    let guard = crate::facade::SharedAccountGuard::new(&root, 1).unwrap();
    let acquire_calls = guard.acquire_calls.clone();
    *runtime.shared.shared_account.write().unwrap() = Some(guard);
    let mut readonly = runtime.fork_parallel_readonly();
    readonly.ensure_session_revision().unwrap();
    assert_eq!(acquire_calls.load(Ordering::SeqCst), 0);
    let response = readonly
        .request(HttpRequest::get("https://synthetic.invalid/read"))
        .await
        .unwrap();
    assert_eq!(response.status, 200);
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert!(
        acquire_calls.load(Ordering::SeqCst) <= 2,
        "expected at most 1 pre-send + 1 post-send SharedAccountGuard acquire, got {}",
        acquire_calls.load(Ordering::SeqCst)
    );
    drop(readonly);
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}

struct DelayedWriteHandoff {
    entered: Arc<tokio::sync::Notify>,
    release: Arc<tokio::sync::Notify>,
    requests: Arc<std::sync::atomic::AtomicUsize>,
}

#[async_trait::async_trait]
impl HttpTransport for DelayedWriteHandoff {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.requests.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(200, request.url, vec![]))
    }

    async fn execute_write_checked(
        &self,
        request: HttpRequest,
        permit: &crate::ports::WritePermit<'_>,
    ) -> Result<HttpResponse> {
        self.entered.notify_one();
        self.release.notified().await;
        let _permit = permit()?;
        self.execute(request).await
    }
}

#[tokio::test]
async fn 写连接池等待期间账号失效时保持零发送() {
    let root = crate::test_tmp::test_temp_dir("write_handoff_account").unwrap();
    for (name, content) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), content).unwrap();
    }
    let entered = Arc::new(tokio::sync::Notify::new());
    let release = Arc::new(tokio::sync::Notify::new());
    let requests = Arc::new(std::sync::atomic::AtomicUsize::new(0));
    let transport = DelayedWriteHandoff {
        entered: entered.clone(),
        release: release.clone(),
        requests: requests.clone(),
    };
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        transport,
        crate::session::FileSessionStore::new(root.join("session")).unwrap(),
    )
    .unwrap();
    *runtime.shared.shared_account.write().unwrap() =
        Some(crate::facade::SharedAccountGuard::new(&root, 1).unwrap());
    let revoke = async {
        entered.notified().await;
        std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
        release.notify_one();
    };
    let ((result, sent), ()) = tokio::join!(
        runtime.request_non_idempotent_with_send_state(HttpRequest::post(
            "https://synthetic.invalid/write",
            vec![]
        )),
        revoke
    );
    assert!(result.unwrap_err().is_shared_account_conflict());
    assert!(!sent);
    assert!(!runtime.has_sent_write());
    assert_eq!(requests.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn 同批后续请求取消只影响本次发送状态() {
    let root = crate::test_tmp::test_temp_dir("write_batch_boundary").unwrap();
    let requests = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        CountingTransport(requests.clone()),
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    let request = || HttpRequest::post("https://synthetic.invalid/write", vec![]);
    runtime.begin_non_idempotent_operation();
    let (first, sent) = runtime
        .request_non_idempotent_with_send_state(request())
        .await;
    first.unwrap();
    assert!(sent);
    runtime.ctx.cancellation.cancel();
    let (second, sent) = runtime
        .request_non_idempotent_with_send_state(request())
        .await;
    assert!(second.is_err());
    assert!(!sent);
    assert!(runtime.has_sent_write());
    assert_eq!(requests.load(Ordering::SeqCst), 1);
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}
