use super::*;
use std::sync::{
    Arc,
    atomic::{AtomicBool, AtomicUsize},
};
use ubaa_core::facade::testing::HttpRequest;

struct InterruptedTransport {
    mock: MockTransport,
    armed: Arc<AtomicBool>,
    writes: Arc<AtomicUsize>,
    after_write: bool,
}

#[async_trait::async_trait]
impl HttpTransport for InterruptedTransport {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let final_write = request.url.ends_with("/signCourseByUser");
        assert!(
            !self.armed.load(Ordering::SeqCst) || self.after_write,
            "合成发送前异常"
        );
        if final_write {
            self.writes.fetch_add(1, Ordering::SeqCst);
        }
        let response = self.mock.execute(request).await?;
        assert!(!final_write, "合成生效后异常");
        Ok(response)
    }
}

#[tokio::test]
async fn 写入前后异常均脱敏且不重试() {
    for after_write in [true, false] {
        let root = test_root("write-panic");
        let store = seed_sessions(&root, true, false);
        let armed = Arc::new(AtomicBool::new(false));
        let writes = Arc::new(AtomicUsize::new(0));
        let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
        install_core(
            &client,
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            InterruptedTransport {
                mock: MockTransport::new([
                    bykc_login_request(),
                    bykc_all_config_request(),
                    signable_bykc_chosen_request(),
                    bykc_sign_write_request(200, r#"{"status":"0","message":"ok"}"#),
                ]),
                armed: armed.clone(),
                writes: writes.clone(),
                after_write,
            },
            MockTransport::new([]),
        );

        armed.store(true, Ordering::SeqCst);
        let signer = client.clone();
        crate::api::simple::panic_wire::async_panic(async move {
            let _ = signer
                .bykc_sign_course(BykcSignRequest {
                    course_id: 42,
                    lat: None,
                    lng: None,
                    sign_type: 1,
                })
                .await;
        });
        assert_eq!(writes.load(Ordering::SeqCst), usize::from(after_write));
        client.dispose().await.unwrap();
        let _ = std::fs::remove_dir_all(root);
    }
}
