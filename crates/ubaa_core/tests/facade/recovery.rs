use super::*;
use ubaa_core::facade::testing::FnTransport;

#[path = "recovery/identity.rs"]
mod identity;

#[test]
fn required_session_recovers_only_the_requested_feature_route() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let root = test_root("required-session");
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let other = Arc::new(AtomicUsize::new(0));
        let response = ubaa_core::facade::testing::sso_fixture_response(
            200,
            "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON",
            include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec(),
        );
        let policy = if route == ConnectionMode::Direct {
            "direct"
        } else {
            "webvpn"
        };
        let config = match policy {
            "direct" => Some(ubaa_core::facade::ConnectionMode::Direct),
            "webvpn" => Some(ubaa_core::facade::ConnectionMode::WebVpn),
            "auto" => None,
            _ => unreachable!(),
        };
        let transport = RecoveryTransport {
            calls: calls.clone(),
            response,
        };
        let client = if route == ConnectionMode::Direct {
            UbaaClient::with_routing(
                transport,
                CountingTransport(other.clone()),
                store,
                config,
                TestProbe::Never,
            )
        } else {
            UbaaClient::with_routing(
                CountingTransport(other.clone()),
                transport,
                store,
                config,
                TestProbe::Never,
            )
        }
        .unwrap();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let recovered = runtime
            .block_on(client.recover_required_session(ReadonlyFeature::Signin))
            .unwrap();
        assert_eq!(recovered.resolution.mode, route);
        assert_eq!(
            recovered.data.user.username.as_deref(),
            Some("fixture-user")
        );
        assert_eq!(calls.load(Ordering::SeqCst), 1);
        assert_eq!(other.load(Ordering::SeqCst), 0);
        let _ = std::fs::remove_dir_all(root);
    }
}

#[test]
fn required_session_without_saved_material_never_contacts_upstream() {
    let root = test_root("required-session-missing");
    let calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(calls.clone()),
        CountingTransport(calls.clone()),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let error = runtime
        .block_on(client.recover_required_session(ReadonlyFeature::Signin))
        .unwrap_err();
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::Direct);
    assert_eq!(calls.load(Ordering::SeqCst), 0);
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct RecoveryTransport {
    calls: Arc<AtomicUsize>,
    response: HttpResponse,
}

#[async_trait]
impl HttpTransport for RecoveryTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        assert!(request.url.contains("/serviceValidate?"));
        self.calls.fetch_add(1, Ordering::SeqCst);
        let mut response = self.response.clone();
        response.final_url = request.url;
        Ok(response)
    }
}

#[test]
fn required_session_distinguishes_expiration_from_temporary_failure() {
    for (status, code, retained) in [
        (503, ErrorCode::UpstreamUnavailable, true),
        (401, ErrorCode::AuthenticationRequired, false),
    ] {
        let root = test_root("required-session-failure");
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1_000,
            last_activity: 1_001,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let client = UbaaClient::with_routing(
            TaggedTransport {
                calls: Arc::new(AtomicUsize::new(0)),
                status,
            },
            CountingTransport(Arc::new(AtomicUsize::new(0))),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let error = runtime
            .block_on(client.recover_required_session(ReadonlyFeature::Signin))
            .unwrap_err();
        assert_eq!(error.error.code, code);
        assert_eq!(error.error.retryable, retained);
        assert_eq!(error.resolution.unwrap().mode, ConnectionMode::Direct);
        assert_eq!(
            client.active_routes().contains(&ConnectionMode::Direct),
            retained
        );
        assert!(client.active_routes().contains(&ConnectionMode::WebVpn));
        let _ = std::fs::remove_dir_all(root);
    }
}

#[test]
fn required_session_auto_preserves_core_feature_route_without_guessing() {
    let root = test_root("required-session-auto");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            None,
        ))
        .unwrap();
    let probe_calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        RecoveryTransport { calls: Arc::default(), response: ubaa_core::facade::testing::sso_fixture_response(
            200,
            "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON",
            include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec(),
        ) },
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        None,
        CountingProbe(probe_calls.clone()),
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let recovered = runtime
        .block_on(client.recover_required_session(ReadonlyFeature::Schedule))
        .unwrap();
    assert_eq!(recovered.resolution.policy, RoutePolicy::Auto);
    assert_eq!(recovered.resolution.mode, ConnectionMode::Direct);
    assert!(!recovered.resolution.diagnostic.used_fallback);
    assert_eq!(probe_calls.load(Ordering::SeqCst), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn required_route_login_failure_never_contacts_the_sibling_route() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let root = test_root("required-route-login");
        let requested = Arc::new(AtomicUsize::new(0));
        let sibling = Arc::new(AtomicUsize::new(0));
        let failing = TaggedTransport {
            calls: requested.clone(),
            status: 503,
        };
        let untouched = CountingTransport(sibling.clone());
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let client = if route == ConnectionMode::Direct {
            UbaaClient::with_routing(failing, untouched, store, None, TestProbe::Never)
        } else {
            UbaaClient::with_routing(untouched, failing, store, None, TestProbe::Never)
        }
        .unwrap();
        let runtime = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        let error = runtime
            .block_on(client.login_required_route(
                route,
                ubaa_core::facade::LoginInput {
                    username: "fixture-user".into(),
                    password: ubaa_core::facade::SecretValue::new("synthetic"),
                },
            ))
            .unwrap_err();
        assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
        assert!(requested.load(Ordering::SeqCst) > 0);
        assert_eq!(sibling.load(Ordering::SeqCst), 0);
        let _ = std::fs::remove_dir_all(root);
    }
}

fn existing_sso_transport(
    requests: Arc<std::sync::Mutex<Vec<HttpRequest>>>,
) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        requests.lock().unwrap().push(request.clone());
        assert_eq!(request.method, ubaa_core::facade::testing::HttpMethod::Get);
        let response = match request.url.as_str() {
            "https://sso.buaa.edu.cn/login" => {
                ubaa_core::facade::testing::sso_fixture_response(302, request.url, Vec::new())
            }
            "https://uc.buaa.edu.cn/api/login?target=https%3A%2F%2Fuc.buaa.edu.cn%2F%23%2Fuser%2Flogin" => {
                ubaa_core::facade::testing::sso_fixture_response(
                    200,
                    request.url,
                    b"ready".to_vec(),
                )
            }
            "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON"
            | "https://uc.buaa.edu.cn/api/uc/userinfo" => {
                ubaa_core::facade::testing::sso_fixture_response(
                    200,
                    request.url,
                    include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec(),
                )
            }
            _ => panic!("不应增加认证请求"),
        };
        Ok(response)
    })
}
#[test]
fn required_route_login_reuses_valid_sso_and_returns_the_pinned_profile() {
    let root = test_root("required-route-existing-sso");
    let requests = Arc::new(std::sync::Mutex::new(Vec::new()));
    let sibling = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        existing_sso_transport(requests.clone()),
        CountingTransport(sibling.clone()),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        None,
        TestProbe::Never,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let result = runtime
        .block_on(client.login_required_route(
            ConnectionMode::Direct,
            ubaa_core::facade::LoginInput {
                username: "fixture-user".into(),
                password: ubaa_core::facade::SecretValue::new("synthetic"),
            },
        ))
        .unwrap();
    assert_eq!(result.pinned_route, ConnectionMode::Direct);
    assert_eq!(result.data.username.as_deref(), Some("fixture-user"));
    assert_eq!(sibling.load(Ordering::SeqCst), 0);
    assert_eq!(requests.lock().unwrap().len(), 2);
    assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);
    let _ = std::fs::remove_dir_all(root);
}

mod fast_connect {
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };
    use ubaa_core::facade::testing::{
        EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteSessionSnapshot,
        RouteSessions,
    };
    use ubaa_core::facade::{ReadonlyFeature, Result, UbaaClient};
    #[derive(Clone, Default)]
    struct Transport(Arc<AtomicUsize>);
    #[async_trait::async_trait]
    impl HttpTransport for Transport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
                return Ok(response);
            }
            Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                request.url,
                include_bytes!(concat!(
                    env!("CARGO_MANIFEST_DIR"),
                    "/../../fixtures/auth/userinfo-success.json"
                ))
                .to_vec(),
            ))
        }
        async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
            self.0.fetch_add(1, Ordering::SeqCst);
            self.execute(request).await
        }
    }
    #[tokio::test]
    async fn 校外直连前置会话校验使用快速连接超时() {
        use ubaa_core::facade::testing::TestProbe;
        let root = std::env::temp_dir()
            .join("ubaa-required-recovery-core")
            .join(uuid::Uuid::new_v4().simple().to_string());
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1001,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let transport = Transport::default();
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            None,
            TestProbe::Fixed(ubaa_core::facade::NetworkState::OffCampus),
        )
        .unwrap();
        client
            .recover_required_session(ReadonlyFeature::Bykc)
            .await
            .unwrap();
        assert!(
            transport.0.load(Ordering::SeqCst) > 0,
            "校外自动策略下的直连前置会话校验必须启用 fast_connect"
        );
        let _ = std::fs::remove_dir_all(&root);
    }
}

#[tokio::test]
async fn 业务认证失效后验票超时在首选路线和网关回退都原样返回() {
    use ubaa_core::facade::testing::{from_webvpn_url, zero_byte_connect_error};
    use ubaa_core::facade::{ErrorKind, UbaaError};

    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let root = ubaa_test_support::test_temp_dir("reauth_timeout").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let transport = FnTransport(|request: HttpRequest| {
            let direct = from_webvpn_url(&request.url).unwrap();
            if direct.contains("/personal/frontend/data/info") {
                return Err(UbaaError::authentication_required("业务认证失效"));
            }
            assert!(direct.starts_with("https://sso.buaa.edu.cn/login?"));
            Err(UbaaError::new(
                ErrorCode::Timeout,
                ErrorKind::Network,
                true,
                "合成验票超时",
            ))
        });
        let client = match route {
            ConnectionMode::Direct => UbaaClient::with_routing(
                transport.clone(),
                transport,
                store,
                Some(route),
                TestProbe::Never,
            ),
            ConnectionMode::WebVpn => UbaaClient::with_routing(
                FnTransport(|_| Err(zero_byte_connect_error("直连不可达"))),
                transport,
                store,
                None,
                TestProbe::Fixed(NetworkState::Unknown),
            ),
        }
        .unwrap();
        let failure = client.portal_profile().await.unwrap_err();
        let resolution = failure.resolution.unwrap();
        assert_eq!(resolution.mode, route);
        assert_eq!(
            resolution.diagnostic.used_fallback,
            route == ConnectionMode::WebVpn
        );
        assert_eq!(failure.error.code, ErrorCode::Timeout);
        assert_eq!(failure.error.message, "合成验票超时");
    }
}
