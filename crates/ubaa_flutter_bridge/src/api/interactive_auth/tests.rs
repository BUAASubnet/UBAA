use super::*;
use crate::api::mirrors::LoginReadiness;
use async_trait::async_trait;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicU64, Ordering},
};
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpMethod, HttpRequest, HttpResponse, HttpTransport,
};
use ubaa_core::facade::{NetworkState, Result, UbaaClient};

struct FixedProbe(NetworkState);

impl GatewayProbe for FixedProbe {
    fn probe(&self, _budget: std::time::Duration) -> NetworkState {
        self.0
    }
}

const PAGE: &str = r#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-bridge-execution"></form><script>config.captcha = { type: 'image', id: 'synthetic-bridge-id' }</script>"#;
// 测试内合成的 1×1 RGBA PNG，像素固定为 [17, 83, 149, 255]。
const PNG: &[u8] = &[
    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0,
    0, 0, 31, 21, 196, 137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 16, 12, 158, 250, 31, 0, 3,
    107, 1, 249, 64, 176, 47, 135, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
];

#[derive(Clone)]
struct Transport {
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    gate: Option<Arc<Gate>>,
}
struct Gate {
    started: tokio::sync::Notify,
    released: tokio::sync::Notify,
}

#[async_trait]
impl HttpTransport for Transport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.requests.lock().unwrap().push(request.clone());
        let image = request.url.contains("/captcha?");
        if image && let Some(gate) = &self.gate {
            gate.started.notify_one();
            gate.released.notified().await;
        }
        Ok(HttpResponse::new(
            200,
            request.url,
            if image {
                PNG.to_vec()
            } else {
                PAGE.as_bytes().to_vec()
            },
        ))
    }
}

struct Fixture {
    bridge: Arc<BridgeClient>,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    root: std::path::PathBuf,
}

impl Fixture {
    fn new(gate: Option<Arc<Gate>>) -> Self {
        static NEXT: AtomicU64 = AtomicU64::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-bridge-interactive-{}-{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        ));
        let bridge = Arc::new(BridgeClient::open(root.to_string_lossy().into_owned()).unwrap());
        let requests = Arc::new(Mutex::new(Vec::new()));
        let direct = Transport {
            requests: requests.clone(),
            gate,
        };
        let webvpn = Transport {
            requests: requests.clone(),
            gate: None,
        };
        let core = UbaaClient::with_routing(
            direct,
            webvpn,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            FixedProbe(NetworkState::Campus),
        )
        .unwrap();
        bridge.replace_core_for_test(core);
        Self {
            bridge,
            requests,
            root,
        }
    }
}
impl Drop for Fixture {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.root);
    }
}

#[tokio::test]
async fn synchronous_cancel_does_not_wait_for_network_lock_or_start_queued_prepare() {
    let fixture = Fixture::new(None);
    let login = fixture
        .bridge
        .begin_interactive_login("synthetic-bridge-account".into())
        .unwrap();
    fixture.bridge.cancel_interactive_login();
    let result = fixture
        .bridge
        .login(
            "synthetic-bridge-account".into(),
            "synthetic-bridge-password".into(),
            Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
        )
        .await;
    assert_eq!(
        result.unwrap_err().code,
        super::super::client::BridgeErrorCode::InvalidInput
    );
    assert_eq!(fixture.requests.lock().unwrap().len(), 0);
}

#[tokio::test]
async fn late_image_cannot_escape_after_synchronous_cancel() {
    let gate = Arc::new(Gate {
        started: tokio::sync::Notify::new(),
        released: tokio::sync::Notify::new(),
    });
    let fixture = Fixture::new(Some(gate.clone()));
    let login = fixture
        .bridge
        .begin_interactive_login("synthetic-bridge-account".into())
        .unwrap();
    let bridge = fixture.bridge.clone();
    let pending = tokio::spawn(async move {
        bridge
            .login(
                "synthetic-bridge-account".into(),
                "synthetic-bridge-password".into(),
                Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
            )
            .await
    });
    gate.started.notified().await;
    fixture.bridge.cancel_interactive_login();
    gate.released.notify_one();
    assert_eq!(
        pending.await.unwrap().unwrap_err().code,
        super::super::client::BridgeErrorCode::InvalidInput
    );
    assert_eq!(fixture.requests.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn dispose_revokes_before_waiting_for_network_and_is_terminal() {
    let gate = Arc::new(Gate {
        started: tokio::sync::Notify::new(),
        released: tokio::sync::Notify::new(),
    });
    let fixture = Fixture::new(Some(gate.clone()));
    let login = fixture
        .bridge
        .begin_interactive_login("synthetic-bridge-account".into())
        .unwrap();
    let bridge = fixture.bridge.clone();
    let pending = tokio::spawn(async move {
        bridge
            .login(
                "synthetic-bridge-account".into(),
                "synthetic-bridge-password".into(),
                Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
            )
            .await
    });
    gate.started.notified().await;
    let bridge = fixture.bridge.clone();
    let disposal = tokio::spawn(async move { bridge.dispose().await });
    tokio::task::yield_now().await;
    assert!(
        fixture
            .bridge
            .begin_interactive_login("synthetic-next-account".into())
            .is_err()
    );
    gate.released.notify_one();
    assert!(pending.await.unwrap().is_err());
    disposal.await.unwrap().unwrap();
    assert_eq!(fixture.requests.lock().unwrap().len(), 2);
}

#[tokio::test]
async fn dedicated_frames_and_debug_do_not_expand_ordinary_login_contract() {
    let fixture = Fixture::new(None);
    let failed = fixture
        .bridge
        .login(
            "synthetic-bridge-account".into(),
            "synthetic-bridge-password".into(),
            None,
        )
        .await
        .unwrap();
    assert_eq!(failed.readiness, LoginReadiness::NoneReady);
    assert_eq!(failed.routes.len(), 2);
    assert!(failed.routes.iter().all(|route| {
        let error = route.error.as_ref().expect("failed route must carry error");
        error.code == super::super::client::BridgeErrorCode::UpstreamChanged
            && error.auth_stage.as_deref() == Some("login_page")
            && error.auth_reason.as_deref() == Some("login_page_invalid")
    }));
    assert_eq!(fixture.requests.lock().unwrap().len(), 2);
    assert!(
        fixture
            .requests
            .lock()
            .unwrap()
            .iter()
            .all(|request| request.method == HttpMethod::Get && !request.url.contains("/captcha?"))
    );
    let login = fixture
        .bridge
        .begin_interactive_login("synthetic-bridge-account".into())
        .unwrap();
    let interactive = fixture
        .bridge
        .login(
            "synthetic-bridge-account".into(),
            "synthetic-bridge-password".into(),
            Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
        )
        .await
        .unwrap();
    let captcha_route = interactive
        .routes
        .iter()
        .find(|route| route.frame.is_some())
        .expect("at least one route has captcha frame");
    let frame = captcha_route.frame.as_ref().unwrap();
    assert_eq!((frame.width, frame.height), (1, 1));
    assert_eq!(frame.rgba, [17, 83, 149, 255]);
    let answer = BridgeCaptchaAnswer {
        challenge: captcha_route.challenge.as_ref().unwrap().clone(),
        answer: "synthetic-bridge-answer".into(),
    };
    let debug = format!("{login:?} {interactive:?} {frame:?} {answer:?}");
    for value in [
        "synthetic-bridge-account",
        "synthetic-bridge-answer",
        "synthetic-bridge-id",
        "synthetic-bridge-execution",
        "17, 83, 149",
    ] {
        assert!(!debug.contains(value));
    }
}

#[tokio::test]
async fn foreign_handles_and_cancelled_route_challenges_never_send_answers() {
    let fixture = Fixture::new(None);
    let foreign = Fixture::new(None);
    let login = fixture
        .bridge
        .begin_interactive_login("synthetic-bridge-account".into())
        .unwrap();
    assert!(
        foreign
            .bridge
            .login(
                "synthetic-bridge-account".into(),
                "synthetic-bridge-password".into(),
                Some(crate::frb_generated::RustAutoOpaque::new(login.clone()))
            )
            .await
            .is_err()
    );
    assert_eq!(foreign.requests.lock().unwrap().len(), 0);
    let prepared = fixture
        .bridge
        .login(
            "synthetic-bridge-account".into(),
            "synthetic-bridge-password".into(),
            Some(crate::frb_generated::RustAutoOpaque::new(login.clone())),
        )
        .await
        .unwrap();
    let challenge = prepared
        .routes
        .iter()
        .find_map(|route| route.challenge.clone())
        .expect("challenge");
    challenge.inner.cancel();
    let before = fixture.requests.lock().unwrap().len();
    assert!(
        fixture
            .bridge
            .submit_interactive_login(
                &login,
                "synthetic-bridge-account".into(),
                "synthetic-bridge-password".into(),
                vec![BridgeCaptchaAnswer {
                    challenge,
                    answer: "synthetic-bridge-answer".into()
                }]
            )
            .await
            .is_err()
    );
    assert_eq!(fixture.requests.lock().unwrap().len(), before);
}

const ACCOUNT: &str = "synthetic-candidate";
const PASSWORD: &str = "synthetic-password";

fn candidate(root: &std::path::Path) -> BridgeClient {
    use ubaa_core::facade::testing::{FnTransport, sso_fixture_response, sso_fixture_ticket};
    let transport = FnTransport(|request: HttpRequest| {
        if let Some(ticket) = sso_fixture_ticket(&request) {
            return Ok(ticket);
        }
        let (status, body) = if request.method == HttpMethod::Post {
            if String::from_utf8_lossy(&request.body).contains("reject") {
                (401, format!("登录失败 {ACCOUNT}"))
            } else {
                (200, "合成登录成功".into())
            }
        } else if request.url.contains("/serviceValidate") {
            (200, serde_json::json!({"code":0,"data":{"username": ACCOUNT,"schoolid": ACCOUNT,"name":"合成用户"}}).to_string())
        } else if request.url.contains("/cas/login") {
            (503, "合成业务请求".into())
        } else {
            (200, r#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution"></form>"#.into())
        };
        Ok(sso_fixture_response(status, request.url, body.into_bytes()))
    });
    let core = UbaaClient::with_routing(
        transport.clone(),
        transport,
        ubaa_core::session::MemorySessionStore::default(),
        Some(ConnectionMode::Direct),
        FixedProbe(NetworkState::Campus),
    )
    .unwrap();
    BridgeClient::from_core_at(root.into(), core)
}

async fn submit_candidate(client: &BridgeClient, password: &str) -> BridgeInteractiveLoginOutcome {
    let login = client.begin_interactive_login(ACCOUNT.into()).unwrap();
    client
        .login(
            ACCOUNT.into(),
            password.into(),
            Some(RustAutoOpaque::new(login)),
        )
        .await
        .unwrap()
}

#[tokio::test]
async fn 候选账号激活后导出登录和业务请求且拒绝或取消不发布() {
    for action in ["激活", "拒绝", "取消", "身份不符"] {
        let root = ubaa_test_support::test_temp_dir("bridge-candidate").unwrap();
        let client = candidate(&root);
        client.begin_login_candidate().unwrap();
        let result = submit_candidate(&client, PASSWORD).await;
        client
            .continue_interactive_login(&result.login, ConnectionMode::Direct, false)
            .await
            .unwrap();
        assert!(
            !client
                .export_raw_diagnostics()
                .await
                .contains("合成登录成功")
        );
        match action {
            "拒绝" => client.discard_pending_login_diagnostics().await,
            "取消" => client.cancel_interactive_login(),
            "身份不符" => {
                client
                    .current_client()
                    .unwrap()
                    .confirm_pending_login_diagnostics("other")
                    .await;
            }
            _ => {}
        }
        client
            .bind_account_generation(1, true, Some(ACCOUNT.into()))
            .unwrap();
        client
            .activate_account("a".repeat(32), ACCOUNT.into(), vec![7; 32])
            .await
            .unwrap();
        let session = root
            .join("accounts")
            .join("a".repeat(32))
            .join("session.enc");
        assert_eq!(session.exists(), action == "激活");
        let report = client.export_raw_diagnostics().await;
        if action == "激活" {
            let (reopened, _) = BridgeClient::open_account(
                root.to_string_lossy().into_owned(),
                "a".repeat(32),
                ACCOUNT.into(),
                vec![7; 32],
            )
            .unwrap();
            assert!(
                reopened
                    .current_client()
                    .unwrap()
                    .active_routes()
                    .contains(&ConnectionMode::Direct)
            );
            reopened.dispose().await.unwrap();
            assert!(report.contains("合成登录成功"));
            let _ = client.bykc_profile().await;
            assert!(
                client
                    .export_raw_diagnostics()
                    .await
                    .contains("合成业务请求")
            );
        } else {
            assert!(!report.contains("合成登录成功"));
        }
    }
}

#[tokio::test]
async fn 仅未绑定的候选账号可导出脱敏的失败请求() {
    for bound in [false, true] {
        let root = ubaa_test_support::test_temp_dir("bridge-failed").unwrap();
        let client = candidate(&root);
        if bound {
            client
                .bind_account_generation(1, true, Some(ACCOUNT.into()))
                .unwrap();
        } else {
            client.begin_login_candidate().unwrap();
        }
        let failed = submit_candidate(&client, "reject-password").await;
        assert_eq!(failed.readiness, LoginReadiness::NoneReady);
        let text = client.export_raw_diagnostics().await;
        assert_eq!(text.contains("登录失败"), !bound);
        assert!(!text.contains(ACCOUNT));
        assert!(!text.contains("reject-password"));
        if !bound {
            let next = client.begin_interactive_login(ACCOUNT.into()).unwrap();
            assert!(!client.export_raw_diagnostics().await.contains("登录失败"));
            client
                .login(
                    ACCOUNT.into(),
                    PASSWORD.into(),
                    Some(RustAutoOpaque::new(next)),
                )
                .await
                .unwrap();
            assert!(!client.export_raw_diagnostics().await.contains("登录失败"));
        }
    }
}
