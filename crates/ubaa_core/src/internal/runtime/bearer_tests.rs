use super::*;
use std::sync::atomic::AtomicUsize;

#[derive(Clone)]
pub(super) struct BearerTransport(pub(super) Arc<AtomicUsize>);
#[async_trait::async_trait]
impl HttpTransport for BearerTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        assert!(!request.headers.contains_key("Cookie"));
        let mut response = HttpResponse::new(200, request.url, b"{}".to_vec());
        response.headers.insert(
            "Set-Cookie".into(),
            vec!["NAV=forbidden; Path=/; Secure".into()],
        );
        Ok(response)
    }
}

async fn stopped_before_delivery(write: bool, transfer_cancel: bool) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_internal_runtime_bearer").unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        BearerTransport(calls.clone()),
        crate::session::EncryptedFileSessionStore::fixture(root.join("session")).unwrap(),
    )
    .unwrap();
    runtime
        .set_scoped_cookie("NAV=private; Path=/; Secure", "https://synthetic.invalid")
        .unwrap();
    let transfer = crate::domain::bhpan::transfer::BhpanTransfer::new();
    let closed = runtime.shared.consumer_closed.read().unwrap().clone();
    let first = AtomicBool::new(true);
    let result = runtime
        .request_bearer_only_checked(
            HttpRequest::get("https://synthetic.invalid/bearer"),
            write,
            |_| {
                if first.swap(false, Ordering::SeqCst) {
                    if transfer_cancel {
                        transfer.cancel();
                    } else {
                        closed.cancel();
                    }
                    return Ok(());
                }
                transfer.ensure_active()
            },
        )
        .await;
    let sent = calls.load(Ordering::SeqCst);
    let crossed = runtime.take_non_idempotent_boundary_crossed();
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
    assert!(result.is_err());
    assert_eq!(sent, 0);
    assert!(!crossed);
}

#[tokio::test]
async fn bearer读取发送前关闭保持零发送() {
    stopped_before_delivery(false, false).await;
}
#[tokio::test]
async fn bearer写入发送前关闭保持零发送() {
    stopped_before_delivery(true, false).await;
}

#[tokio::test]
async fn bearer请求隔离导航cookie() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_internal_runtime_bearer").unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        BearerTransport(calls.clone()),
        crate::session::EncryptedFileSessionStore::fixture(&root).unwrap(),
    )
    .unwrap();
    runtime
        .request_bearer_only(HttpRequest::get("https://synthetic.invalid/bearer"), false)
        .await
        .unwrap();
    assert!(
        runtime
            .cookie_value("NAV", "https://synthetic.invalid")
            .unwrap()
            .is_none()
    );
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert!(!runtime.take_non_idempotent_boundary_crossed());
    drop(runtime);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn bearer取消文件任务必须在发送前重新核对() {
    stopped_before_delivery(true, true).await;
}
