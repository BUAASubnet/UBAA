use super::*;
use std::sync::Mutex;
use tokio::sync::Notify;
use ubaa_core::facade::{DualLoginInput, LoginReadiness, SecretValue};

#[derive(Clone, Default)]
struct 合成传输 {
    status: Arc<Mutex<u16>>,
    gate: Arc<Mutex<Option<Arc<Gate>>>>,
    validations: Arc<AtomicUsize>,
}

#[derive(Default)]
struct Gate {
    started: Notify,
    finish: Notify,
}

#[async_trait]
impl HttpTransport for 合成传输 {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let url = ubaa_core::facade::testing::from_webvpn_url(&request.url)
            .unwrap_or_else(|_| request.url.clone());
        let status = if url.contains("/serviceValidate?") {
            self.validations.fetch_add(1, Ordering::SeqCst);
            *self.status.lock().unwrap()
        } else if url.starts_with("https://sso.buaa.edu.cn/login") {
            302
        } else {
            assert!(
                url.contains("/api/login")
                    || url.contains("/wengine-vpn/cookie")
                    || url.ends_with("/logout")
            );
            200
        };
        let gate = if url.contains("/serviceValidate?") {
            self.gate.lock().unwrap().take()
        } else {
            None
        };
        if let Some(gate) = gate {
            gate.started.notify_one();
            gate.finish.notified().await;
        }
        Ok(ubaa_core::facade::testing::sso_fixture_response(status, request.url, br#"{"code":0,"data":{"schoolid":"fixture-a","username":"fixture-a","name":"synthetic"}}"#.to_vec()))
    }
}

fn 输入() -> DualLoginInput {
    DualLoginInput {
        username: "fixture-a".into(),
        password: SecretValue::new("synthetic-only"),
    }
}

async fn 客户端(policy: &str) -> (UbaaClient, 合成传输) {
    let (client, transport, _) = 客户端和目录(policy).await;
    (client, transport)
}

async fn 客户端和目录(policy: &str) -> (UbaaClient, 合成传输, std::path::PathBuf) {
    let transport = 合成传输::default();
    *transport.status.lock().unwrap() = 200;
    let root = test_root("identity");
    let config = match policy {
        "direct" => Some(ubaa_core::facade::ConnectionMode::Direct),
        "webvpn" => Some(ubaa_core::facade::ConnectionMode::WebVpn),
        "auto" => None,
        _ => unreachable!(),
    };
    let client = ubaa_core::facade::testing::with_routing_in_config_directory(
        transport.clone(),
        transport.clone(),
        &root,
        TestProbe::Never,
    )
    .unwrap();
    ubaa_core::facade::testing::set_route_pin(&client, config);
    assert_eq!(
        client.login(输入()).await.unwrap().readiness,
        LoginReadiness::AllReady
    );
    (client, transport, root)
}

#[tokio::test]
async fn 作废的准备不能撤销继任登录的身份票据() {
    let (client, _) = 客户端("direct").await;
    let control = client.interactive_login_cancellation();
    let queued = control.begin("fixture-b").unwrap();
    let current = control.begin("fixture-a").unwrap();
    assert_eq!(
        client.login_for(&current, 输入()).await.unwrap().readiness,
        LoginReadiness::AllReady
    );
    let identity = client.take_verified_login_identity().unwrap();
    assert_eq!(
        client
            .prepare_interactive_login_for(&queued)
            .await
            .unwrap_err()
            .code,
        ErrorCode::InvalidInput
    );
    assert_eq!(
        client.validate_login_identity(&identity).unwrap(),
        "fixture-a"
    );
    client.consume_login_identity(&identity).unwrap();
}

#[tokio::test]
async fn 并发消费同一身份票据只成功一次() {
    let (mut parent, _) = 客户端("direct").await;
    let identity = parent.take_verified_login_identity().unwrap();
    let client = tokio::sync::Mutex::new(&mut parent);
    let start = tokio::sync::Barrier::new(2);
    let consume = || async {
        start.wait().await;
        client.lock().await.consume_login_identity(&identity)
    };
    let (first, second) =
        tokio::time::timeout(ubaa_core::facade::testing::TEST_HANG_TIMEOUT, async {
            tokio::join!(consume(), consume())
        })
        .await
        .expect("两个消费者须在局部期限内完成");
    assert_ne!(first.is_ok(), second.is_ok());
    assert_eq!(
        first.and(second).unwrap_err().code,
        ErrorCode::PermissionDenied
    );
}

#[tokio::test]
async fn 主会话401撤销未取身份能力() {
    for route in ["direct", "webvpn"] {
        let (parent, transport) = 客户端(route).await;

        *transport.status.lock().unwrap() = 401;
        let error = parent
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert!(
            parent.take_verified_login_identity().is_err(),
            "明确401后仍签发旧能力"
        );
    }
}

#[tokio::test]
async fn 正常刷新和临时503保留已取与未取能力() {
    for route in ["direct", "webvpn"] {
        for taken in [false, true] {
            let (parent, transport) = 客户端(route).await;
            let old = taken.then(|| parent.take_verified_login_identity().unwrap());
            parent
                .recover_required_session(ReadonlyFeature::Schedule)
                .await
                .unwrap();

            *transport.status.lock().unwrap() = 503;
            let error = parent
                .recover_required_session(ReadonlyFeature::Schedule)
                .await
                .unwrap_err();
            assert_eq!(error.error.code, ErrorCode::UpstreamUnavailable);
            assert!(error.error.retryable);
            let old = old.unwrap_or_else(|| parent.take_verified_login_identity().unwrap());
            assert_eq!(parent.validate_login_identity(&old).unwrap(), "fixture-a");
        }
    }
}
