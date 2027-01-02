use std::sync::Arc;
use std::time::{Duration, Instant};

use async_trait::async_trait;
use tokio::sync::Barrier;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, ExpectedRequest, HttpMethod, HttpRequest, HttpResponse,
    HttpTransport, MockTransport, RouteSessionSnapshot, RouteSessions, StoredCookie,
    sso_fixture_ticket, to_webvpn_url,
};
use ubaa_core::facade::{
    ConnectionMode, DualLoginInput, ErrorCode, LoginReadiness, Result, RouteLoginState,
    SecretValue, UbaaClient,
};

use crate::auth::common::{
    basic_direct_transport, login_page, persisted_store, redirect, response, set_cookie,
};

fn basic_webvpn_transport() -> MockTransport {
    let direct_login = "https://sso.buaa.edu.cn/login";
    let direct_landing = "https://uc.buaa.edu.cn/landing";
    let direct_status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let login = to_webvpn_url(direct_login).unwrap();
    let landing = to_webvpn_url(direct_landing).unwrap();
    let status = to_webvpn_url(direct_status).unwrap();
    MockTransport::with_sso_checks([
        ExpectedRequest::new(
            HttpMethod::Get,
            &login,
            set_cookie(
                response(200, &login, login_page()),
                "WEBVPN_ROUTE=fixture; Domain=d.buaa.edu.cn; Path=/; Secure",
            ),
        ),
        ExpectedRequest::new(HttpMethod::Post, &login, redirect(&login, &landing)),
        ExpectedRequest::new(
            HttpMethod::Get,
            &status,
            response(
                200,
                &status,
                r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#,
            ),
        ),
    ])
}

#[tokio::test]
async fn dual_login_keeps_direct_slot_when_webvpn_route_fails() {
    let session_dir1 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let (direct_transport, _unused_memory_store) = basic_direct_transport(&session_dir1);
    let root = std::env::temp_dir().join(format!("ubaa-dual-login-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let file_store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let client = UbaaClient::with_transports(
        direct_transport,
        MockTransport::with_sso_checks([]),
        file_store.clone(),
    )
    .unwrap();

    let outcome = client
        .login(DualLoginInput {
            username: "fixture-user".into(),
            password: SecretValue::new("fixture-password"),
        })
        .await
        .unwrap();

    assert_eq!(outcome.readiness, LoginReadiness::Partial);
    assert_eq!(outcome.routes.len(), 2);
    assert_eq!(outcome.routes[0].route, ConnectionMode::Direct);
    assert_eq!(outcome.routes[0].state, RouteLoginState::Ready);
    assert_eq!(outcome.routes[1].route, ConnectionMode::WebVpn);
    assert_eq!(outcome.routes[1].state, RouteLoginState::Failed);
    let dual = file_store.routes().unwrap().unwrap();
    assert!(dual.direct.is_some());
    assert!(dual.webvpn.is_none());
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn dual_login_persists_both_routes_without_a_false_sibling_conflict() {
    let session_dir2 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let (direct_transport, _unused_memory_store) = basic_direct_transport(&session_dir2);
    let root = std::env::temp_dir().join(format!(
        "ubaa-dual-login-both-routes-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let file_store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let client = UbaaClient::with_transports(
        direct_transport,
        basic_webvpn_transport(),
        file_store.clone(),
    )
    .unwrap();

    let outcome = client
        .login(DualLoginInput {
            username: "fixture-user".into(),
            password: SecretValue::new("fixture-password"),
        })
        .await
        .unwrap();

    assert_eq!(outcome.readiness, LoginReadiness::AllReady);
    assert_eq!(
        client.active_routes(),
        vec![ConnectionMode::Direct, ConnectionMode::WebVpn]
    );
    let dual = file_store.routes().unwrap().unwrap();
    let direct = dual.direct().unwrap();
    let webvpn = dual.webvpn().unwrap();
    assert!(
        direct
            .cookies
            .iter()
            .any(|cookie| cookie.name == "PRELOGIN")
    );
    assert!(
        direct
            .cookies
            .iter()
            .all(|cookie| cookie.name != "WEBVPN_ROUTE")
    );
    assert!(
        webvpn
            .cookies
            .iter()
            .any(|cookie| cookie.name == "WEBVPN_ROUTE")
    );
    assert!(
        webvpn
            .cookies
            .iter()
            .all(|cookie| cookie.name != "PRELOGIN")
    );
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn stale_aggregate_logout_preserves_both_newer_slots() {
    let root = std::env::temp_dir().join(format!("ubaa-dual-stale-logout-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store.save_routes(&dual_snapshot("initial")).unwrap();
    let client = UbaaClient::with_transports(
        MockTransport::with_sso_checks([]),
        MockTransport::with_sso_checks([]),
        store.clone(),
    )
    .unwrap();
    let newer = dual_snapshot("newer");
    store.save_routes(&newer).unwrap();

    let error = client.logout().await.unwrap_err();

    assert_eq!(error.code, ErrorCode::InternalError);
    assert!(error.retryable);
    assert_eq!(store.routes().unwrap(), Some(newer));
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn aggregate_logout_opened_empty_rejects_a_later_external_session() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-dual-empty-then-stale-logout-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let client = UbaaClient::with_transports(
        MockTransport::with_sso_checks([]),
        MockTransport::with_sso_checks([]),
        store.clone(),
    )
    .unwrap();
    let newer = dual_snapshot("newer");
    store.save_routes(&newer).unwrap();

    let error = client.logout().await.unwrap_err();

    assert_eq!(error.code, ErrorCode::InternalError);
    assert!(error.retryable);
    assert_eq!(store.routes().unwrap(), Some(newer));
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn aggregate_logout_without_slots_skips_both_routes() {
    let root = ubaa_test_support::test_temp_dir("empty_logout").unwrap();
    let mock = MockTransport::new([]);
    let client = UbaaClient::with_transports(
        mock.clone(),
        mock.clone(),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
    )
    .unwrap();
    client.logout().await.unwrap();
    tokio::task::yield_now().await;
    assert_eq!(mock.requests().unwrap(), []);
}

#[derive(Clone)]
struct HangingLogout {
    entered: tokio::sync::mpsc::UnboundedSender<HttpRequest>,
}

#[async_trait]
impl HttpTransport for HangingLogout {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.entered.send(request).unwrap();
        std::future::pending().await
    }
}

#[tokio::test]
async fn 注销后立即关闭客户端仍发出远端请求并在两秒后停止等待() {
    let root = ubaa_test_support::test_temp_dir("detached_logout").unwrap();
    let store = persisted_store(&root);
    let (entered, mut requests) = tokio::sync::mpsc::unbounded_channel();
    let client =
        UbaaClient::with_transports(HangingLogout { entered }, MockTransport::new([]), store)
            .unwrap();
    let close = client.close_control();
    let start = Instant::now();
    client.logout().await.unwrap();
    close.close();
    drop(client);

    let request = tokio::time::timeout(Duration::from_secs(1), requests.recv())
        .await
        .unwrap()
        .expect("关闭客户端后仍应发送注销请求");
    assert_eq!(request.url, "https://sso.buaa.edu.cn/logout");
    assert_eq!(request.method, HttpMethod::Get);
    assert!(request.headers.contains_key("Cookie"));
    assert!(
        tokio::time::timeout(Duration::from_millis(2500), requests.recv())
            .await
            .unwrap()
            .is_none()
    );
    assert!(start.elapsed() >= Duration::from_secs(2));
}

#[tokio::test]
async fn 两条路线并发注销且共享两秒总预算() {
    let root = ubaa_test_support::test_temp_dir("bounded_logout").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let mut snapshot = dual_snapshot("old");
    snapshot.webvpn.as_mut().unwrap().cookies[0].domain = "d.buaa.edu.cn".into();
    store.save_routes(&snapshot).unwrap();
    let (entered, mut requests) = tokio::sync::mpsc::unbounded_channel();
    let mock = HangingLogout { entered };
    let client = UbaaClient::with_transports(mock.clone(), mock, store.clone()).unwrap();
    let start = Instant::now();
    let logout = client.logout_and_wait();
    tokio::pin!(logout);
    let both = async {
        let mut sent = [
            requests.recv().await.unwrap(),
            requests.recv().await.unwrap(),
        ];
        sent.sort_by(|a, b| b.url.cmp(&a.url));
        let url = "https://sso.buaa.edu.cn/logout";
        assert_eq!(sent[0].url, url);
        assert_eq!(sent[1].url, to_webvpn_url(url).unwrap());
        for (request, route) in sent.iter().zip(["Direct", "WebVpn"]) {
            assert_eq!(request.method, HttpMethod::Get);
            let expected = format!("SESSION-old-{route}=fixture-cookie-old-{route}");
            assert!(
                request
                    .headers
                    .get("Cookie")
                    .is_some_and(|cookie| cookie == &expected)
            );
        }
        assert!(store.routes().unwrap().is_none());
    };
    tokio::select! {
        () = both => {},
        _ = &mut logout => panic!("两条路线都应在超时前发出"),
    }
    assert!(start.elapsed() < Duration::from_millis(200));
    tokio::time::timeout(Duration::from_millis(2500), logout)
        .await
        .unwrap()
        .unwrap();
    assert!(start.elapsed() >= Duration::from_secs(2));
    assert!(requests.try_recv().is_err());
}

#[tokio::test]
async fn 注销响应不能给下一次登录写入_cookie() {
    let root = ubaa_test_support::test_temp_dir("logout_response").unwrap();
    let store = persisted_store(&root);
    let url = "https://sso.buaa.edu.cn/logout";
    let direct = MockTransport::new([ExpectedRequest::new(
        HttpMethod::Get,
        url,
        set_cookie(
            response(200, url, Vec::new()),
            "STALE=fixture; Path=/; Secure",
        ),
    )]);
    let vpn = MockTransport::new([]);
    let client = UbaaClient::with_transports(direct.clone(), vpn.clone(), store).unwrap();
    client.logout_and_wait().await.unwrap();
    assert_eq!(direct.write_requests().unwrap().len(), 1);
    assert_eq!(vpn.requests().unwrap(), []);
    let _ = client
        .login_required_route(ConnectionMode::Direct, super::common::login_input())
        .await;
    let sent = direct.requests().unwrap();
    assert!(sent[1].url.ends_with("/login"));
    assert!(!sent[1].headers.contains_key("Cookie"));
}

#[tokio::test]
async fn 聚合注销删除会话且旧修订不能覆盖下次登录() {
    let root = std::env::temp_dir().join(format!(
        "ubaa-dual-single-logout-cas-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store.save_routes(&dual_snapshot("initial")).unwrap();
    let initial_revision = store.versioned_routes().unwrap().revision;
    let client = UbaaClient::with_transports(
        MockTransport::with_sso_checks([]),
        MockTransport::with_sso_checks([]),
        store.clone(),
    )
    .unwrap();

    client.logout().await.unwrap();

    let final_state = store.versioned_routes().unwrap();
    assert!(final_state.snapshot.is_none());
    assert!(!store.path().exists());
    store.save_routes(&dual_snapshot("next")).unwrap();
    assert!(store.versioned_routes().unwrap().revision > initial_revision);
    assert_eq!(
        store.replace_routes(initial_revision, None).unwrap(),
        ubaa_core::facade::testing::DualSessionMutation::Conflict
    );
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn aggregate_status_conflict_clears_both_routes_and_stops_sibling_io() {
    let root =
        std::env::temp_dir().join(format!("ubaa-dual-status-conflict-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store.save_routes(&dual_snapshot("initial")).unwrap();
    let direct_status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let direct_transport = MockTransport::with_sso_checks([ExpectedRequest::new(
        HttpMethod::Get,
        direct_status,
        response(
            200,
            direct_status,
            r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#,
        ),
    )]);
    let direct_observer = direct_transport.clone();
    let webvpn_transport = MockTransport::with_sso_checks([]);
    let webvpn_observer = webvpn_transport.clone();
    let client =
        UbaaClient::with_transports(direct_transport, webvpn_transport, store.clone()).unwrap();
    let newer = dual_snapshot("newer");
    store.save_routes(&newer).unwrap();

    let error = client.auth_status().await.unwrap_err();

    assert_eq!(error.code, ErrorCode::InternalError);
    assert!(error.retryable);
    assert_eq!(direct_observer.requests().unwrap().len(), 2);
    assert_eq!(webvpn_observer.requests().unwrap().len(), 0);
    assert_eq!(client.active_routes().len(), 0);
    assert_eq!(store.routes().unwrap(), Some(newer));

    let repeated_login = client
        .login(DualLoginInput {
            username: "fixture-user".into(),
            password: SecretValue::new("fixture-password"),
        })
        .await
        .unwrap_err();
    assert_eq!(repeated_login.code, ErrorCode::InternalError);
    let repeated = client.auth_status().await.unwrap_err();
    assert_eq!(repeated.code, ErrorCode::InternalError);
    let repeated_logout = client.logout().await.unwrap_err();
    assert_eq!(repeated_logout.code, ErrorCode::InternalError);
    assert_eq!(direct_observer.requests().unwrap().len(), 2);
    assert_eq!(webvpn_observer.requests().unwrap().len(), 0);
    let _ = std::fs::remove_dir_all(root);
}

fn dual_snapshot(label: &str) -> RouteSessions {
    let slot = |route| RouteSessionSnapshot {
        cookies: vec![StoredCookie::fixture(
            format!("SESSION-{label}-{route:?}"),
            format!("fixture-cookie-{label}-{route:?}"),
        )],
        authenticated_at: 1,
        last_activity: 1,
    };
    RouteSessions::new(
        Some(slot(ConnectionMode::Direct)),
        Some(slot(ConnectionMode::WebVpn)),
    )
}

#[tokio::test]
async fn stale_client_cannot_recreate_a_session_cleared_by_another_process() {
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let transport = MockTransport::with_sso_checks([ExpectedRequest::new(
        HttpMethod::Get,
        status,
        response(
            200,
            status,
            r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#,
        ),
    )]);
    let observer = transport.clone();
    let session_dir4 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = persisted_store(&session_dir4);
    let stale_client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    store
        .replace_routes(store.versioned_routes().unwrap().revision, None)
        .unwrap();

    let error = stale_client.recover_user_session().await.unwrap_err().error;

    assert_eq!(error.code, ErrorCode::InternalError);
    assert!(error.retryable);
    assert_eq!(error.message, "local session changed in another process");
    assert!(!error.message.contains("fixture-cookie"));
    assert!(store.routes().unwrap().is_none());
    let next = stale_client.recover_user_session().await.unwrap_err().error;
    assert_eq!(next.code, ErrorCode::InternalError);
    assert!(next.retryable);
    // 会话修订在请求前已被发现，后续无会话状态也不得再产生网络请求。
    assert_eq!(observer.requests().unwrap().len(), 0);
}

#[tokio::test]
async fn concurrent_status_checks_only_one_can_publish_the_new_session_snapshot() {
    let barrier = Arc::new(Barrier::new(2));
    let transport = || ConcurrentStatusTransport {
        barrier: Arc::clone(&barrier),
    };
    let session_dir5 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = persisted_store(&session_dir5);
    let initial_revision = store.versioned_routes().unwrap().revision;
    let first = {
        let http = transport();
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let second = {
        let http = transport();
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let (first, second) = tokio::join!(first.auth_status(), second.auth_status());
    let errors = [first.as_ref().err(), second.as_ref().err()];
    assert_eq!(errors.iter().filter(|error| error.is_some()).count(), 1);
    assert_eq!(
        errors.iter().flatten().next().map(|error| error.code),
        Some(ErrorCode::InternalError)
    );
    let saved = store.versioned_routes().unwrap();
    assert_eq!(saved.revision, initial_revision + 1);
    assert_eq!(
        saved.snapshot.unwrap().direct().unwrap().cookies[0].name,
        "SESSION"
    );
}

#[derive(Clone)]
struct ConcurrentStatusTransport {
    barrier: Arc<Barrier>,
}

#[async_trait]
impl HttpTransport for ConcurrentStatusTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        assert_eq!(request.method, HttpMethod::Get);
        assert!(
            request
                .url
                .starts_with("https://sso.buaa.edu.cn/serviceValidate?")
        );
        self.barrier.wait().await;
        Ok(response(
            200,
            &request.url,
            r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#,
        ))
    }
}

#[tokio::test]
async fn 注销后在途原生桥接不能恢复磁盘会话或回滚旧_cookie() {
    use crate::ibuaa_fixture::Fixture;
    use tokio::sync::Notify;
    use ubaa_core::facade::RoutePolicy;

    #[derive(Clone)]
    struct DelayedSso<T>(T, Arc<Notify>);

    #[async_trait::async_trait]
    impl<T: HttpTransport> HttpTransport for DelayedSso<T> {
        async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            if request.url.contains("/serviceValidate?") {
                self.1.notify_one();
                std::future::pending().await
            } else {
                self.0.execute(request).await
            }
        }
    }

    let fixture = Fixture::new();
    let store = persisted_store(&fixture.root);
    let entered = Arc::new(Notify::new());
    let client = fixture.client_with_transport(
        RoutePolicy::Direct,
        DelayedSso(fixture.sso.clone(), entered.clone()),
    );
    let login = client.login_required_route(ConnectionMode::Direct, Fixture::input());
    tokio::pin!(login);
    tokio::select! {
        () = entered.notified() => {},
        _ = &mut login => panic!("原生桥接应等待验票"),
    }
    client.logout_and_wait().await.unwrap();
    let revision = store.versioned_routes().unwrap().revision;
    assert!(
        tokio::time::timeout(Duration::from_millis(200), login)
            .await
            .unwrap()
            .is_err()
    );
    assert_eq!(store.versioned_routes().unwrap().revision, revision);
    assert!(store.routes().unwrap().is_none());
    assert_eq!(client.active_routes(), []);

    let before = fixture.sso.requests().len();
    let next = client.login_required_route(ConnectionMode::Direct, Fixture::input());
    tokio::pin!(next);
    tokio::select! {
        () = entered.notified() => {},
        _ = &mut next => panic!("新登录应重新验票"),
    }
    assert!(
        !fixture.sso.requests()[before]
            .headers
            .contains_key("Cookie")
    );
}
