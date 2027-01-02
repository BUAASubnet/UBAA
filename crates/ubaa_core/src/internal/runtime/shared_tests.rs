use super::ClientRuntime;
use crate::domain::ConnectionMode;
use crate::error::Result;
use crate::facade::testing::{FnTransport, PanicTransport};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::EncryptedFileSessionStore;
use async_trait::async_trait;
use std::sync::{
    Arc,
    atomic::{AtomicU64, Ordering},
};

#[derive(Clone)]
struct SharedRevokingTransport {
    fence: crate::facade::AccountFence,
    calls: Arc<AtomicU64>,
}
#[async_trait]
impl HttpTransport for SharedRevokingTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.calls.fetch_add(1, Ordering::SeqCst);
        tokio::task::yield_now().await;
        self.fence.revoke();
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    }
}
#[tokio::test]
async fn 共享身份在发送后撤销保留结果未知且旧资格不可再次发送() {
    let root = std::env::temp_dir().join(format!("ubaa-shared-write-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    let fence = crate::facade::AccountFence::new(1);
    let calls = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        SharedRevokingTransport {
            fence: fence.clone(),
            calls: calls.clone(),
        },
        EncryptedFileSessionStore::fixture(root.join("session")).unwrap(),
    )
    .unwrap();
    runtime.account_fence = Some(fence);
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

fn closing_transport(
    closed: crate::transport::CancellationToken,
    calls: Arc<AtomicU64>,
) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        calls.fetch_add(1, Ordering::SeqCst);
        closed.cancel();
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    })
}
#[tokio::test]
async fn 普通关闭只撤销本进程发送资格并区分发送前后终态() {
    let root = std::env::temp_dir().join(format!("ubaa-close-write-{}", uuid::Uuid::new_v4()));
    let calls = Arc::new(AtomicU64::new(0));
    let closed = crate::transport::CancellationToken::new();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        closing_transport(closed.clone(), calls.clone()),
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
    let other = ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store).unwrap();
    assert!(other.ensure_session_revision().is_ok());
    drop((runtime, other));
    std::fs::remove_dir_all(root).unwrap();
}

fn counting_transport(calls: Arc<AtomicU64>) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        calls.fetch_add(1, Ordering::SeqCst);
        Ok(HttpResponse::new(200, request.url, b"{}".to_vec()))
    })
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
        permit()?;
        self.execute(request).await
    }
}

#[tokio::test]
async fn 写连接池等待期间账号失效时保持零发送() {
    let root = ubaa_test_support::test_temp_dir("write_handoff_account").unwrap();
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
        crate::session::EncryptedFileSessionStore::fixture(root.join("session")).unwrap(),
    )
    .unwrap();
    let shared = runtime.shared.clone();
    let fence = crate::facade::AccountFence::new(1);
    *shared.account_fence.write().unwrap() = Some(fence.clone());
    runtime = ClientRuntime::from_route_state(shared.clone(), runtime.ctx);
    let revoke = async {
        entered.notified().await;
        fence.revoke();
        *shared.account_fence.write().unwrap() = Some(crate::facade::AccountFence::new(2));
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
    let root = ubaa_test_support::test_temp_dir("write_batch_boundary").unwrap();
    let requests = Arc::new(AtomicU64::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        counting_transport(requests.clone()),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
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
