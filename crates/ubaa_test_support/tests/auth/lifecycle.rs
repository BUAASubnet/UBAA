use async_trait::async_trait;
use ubaa_core::facade::testing::{
    FileSessionStore, HttpMethod, HttpRequest, HttpResponse, HttpTransport,
};
use ubaa_core::facade::{
    ConnectionMode, DualLoginInput, ErrorCode, ErrorKind, LoginReadiness, Result, RouteLoginState,
    SecretValue, UbaaClient, UbaaError,
};
use ubaa_test_support::{ExpectedRequest, MockTransport};

use crate::common::{
    basic_direct_transport, login_input, login_page, persisted_store, redirect, response,
    set_cookie,
};

#[tokio::test]
async fn prepared_existing_session_is_consumed_without_reentering_sso() {
    let login = "https://sso.buaa.edu.cn/login";
    let landing = "https://uc.buaa.edu.cn/landing";
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let direct_transport = MockTransport::with_sso_checks([
        ExpectedRequest::new(HttpMethod::Get, login, redirect(login, landing)),
        ExpectedRequest::new(
            HttpMethod::Get,
            status,
            response(
                200,
                status,
                r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#,
            ),
        ),
    ]);
    let direct_observer = direct_transport.clone();
    let webvpn_transport = MockTransport::with_sso_checks([]);
    let root = std::env::temp_dir().join(format!(
        "ubaa-dual-existing-session-prepare-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let client = UbaaClient::with_transports(
        direct_transport,
        webvpn_transport,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();

    let preparation = client.prepare_login().await;
    assert_eq!(preparation.routes[0].state, RouteLoginState::Ready);
    assert_eq!(preparation.routes[1].state, RouteLoginState::Failed);
    let outcome = client
        .login(DualLoginInput {
            username: "fixture-user".into(),
            password: SecretValue::new("fixture-password"),
        })
        .await
        .unwrap();

    assert_eq!(outcome.readiness, LoginReadiness::Partial);
    assert_eq!(outcome.routes[0].state, RouteLoginState::Ready);
    assert_eq!(
        outcome
            .profile
            .as_ref()
            .and_then(|user| user.name.as_deref()),
        Some("Fixture User")
    );
    let direct_requests = direct_observer.requests().unwrap();
    assert_eq!(direct_requests.len(), 3);
    assert_eq!(
        direct_requests
            .iter()
            .filter(|request| request.url == login)
            .count(),
        1
    );
    assert!(
        direct_requests
            .iter()
            .all(|request| request.method == HttpMethod::Get)
    );
    direct_observer.assert_exhausted().unwrap();
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn user_info_without_local_session_makes_zero_requests() {
    let transport = MockTransport::with_sso_checks([]);
    let observer = transport.clone();
    let session_dir1 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            ubaa_test_support::FileSessionStore::new(&session_dir1).unwrap(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client.get_user_info().await.unwrap_err();

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(observer.requests().unwrap().len(), 0);
}

#[tokio::test]
async fn prepared_login_cookies_do_not_authorize_user_requests() {
    let login = "https://sso.buaa.edu.cn/login";
    let transport = MockTransport::with_sso_checks([ExpectedRequest::new(
        HttpMethod::Get,
        login,
        set_cookie(
            response(200, login, login_page()),
            "PRELOGIN=fixture; Domain=sso.buaa.edu.cn; Path=/; Secure",
        ),
    )]);
    let observer = transport.clone();
    let session_dir2 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http,
            ubaa_test_support::MockTransport::new([]),
            ubaa_test_support::FileSessionStore::new(&session_dir2).unwrap(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    assert!(client.prepare_login().await.routes[0].error.is_none());
    let profile_error = client.get_user_info().await.unwrap_err();
    let status_error = client.auth_status().await.unwrap().routes[0]
        .error
        .clone()
        .unwrap();

    assert_eq!(profile_error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(status_error.code, "authentication_required");
    assert_eq!(observer.requests().unwrap().len(), 1);
    observer.assert_exhausted().unwrap();
}

#[tokio::test]
async fn persistence_error_after_status_clears_uncommitted_authentication() {
    let session_dir3 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let (transport, store) = basic_direct_transport(&session_dir3);
    let observer = transport.clone();
    let client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store).unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    std::fs::create_dir(session_dir3.join("session.json")).unwrap();
    let persistence_error = client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap_err();
    std::fs::remove_dir(session_dir3.join("session.json")).unwrap();
    let profile_error = client.get_user_info().await.unwrap_err();

    assert_eq!(persistence_error.code, ErrorCode::InternalError);
    assert_eq!(profile_error.error.code, ErrorCode::InternalError);
    assert!(
        FileSessionStore::new(&session_dir3)
            .unwrap()
            .load_dual()
            .unwrap()
            .is_none()
    );
    assert_eq!(observer.requests().unwrap().len(), 4);
}

#[tokio::test]
async fn invalid_status_clears_session_but_server_error_keeps_it() {
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let invalid_transport = MockTransport::with_sso_checks([ExpectedRequest::new(
        HttpMethod::Get,
        status,
        response(401, status, Vec::new()),
    )]);
    let session_dir4 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let invalid_store = persisted_store(&session_dir4);
    let invalid_client = {
        let http = invalid_transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            invalid_store.clone(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let error = invalid_client.auth_status().await.unwrap().routes[0]
        .error
        .clone()
        .unwrap();
    assert_eq!(error.code, "authentication_required");
    assert!(invalid_store.load_dual().unwrap().is_none());

    let server_transport = MockTransport::with_sso_checks([ExpectedRequest::new(
        HttpMethod::Get,
        status,
        response(503, status, Vec::new()),
    )]);
    let session_dir5 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let server_store = persisted_store(&session_dir5);
    let server_client = {
        let http = server_transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            server_store.clone(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let error = server_client.auth_status().await.unwrap().routes[0]
        .error
        .clone()
        .unwrap();
    assert_eq!(error.code, "upstream_unavailable");
    assert!(server_store.load_dual().unwrap().is_some());
}

#[tokio::test]
async fn 未知验票正文保留会话并报告解析错误() {
    for body in [
        "<!DOCTYPE html><html>统一身份认证</html>",
        "<!doctype html><HTML><body>signed out</body></HTML>",
        "<!DoCtYpE hTmL><html><body>signed out</body></html>",
        "<HTML><body>signed out</body></HTML>",
        "<HtMl><body>signed out</body></HtMl>",
        "temporarily not json",
    ] {
        let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
        let transport = MockTransport::with_sso_checks([ExpectedRequest::new(
            HttpMethod::Get,
            status,
            response(200, status, body),
        )]);
        let session_dir6 = ubaa_test_support::test_temp_dir("sessions").unwrap();
        let store = persisted_store(&session_dir6);
        let client = {
            let http = transport;
            let client =
                ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                    .unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
            client
        };

        let error = client.auth_status().await.unwrap().routes[0]
            .error
            .clone()
            .unwrap();

        assert_eq!(error.code, "parse_error");
        assert!(store.load_dual().unwrap().is_some());
    }
}

#[tokio::test]
async fn uc资料失败保留主会话且显式退出始终清理本地状态() {
    let userinfo = "https://uc.buaa.edu.cn/api/uc/userinfo";
    for body in [
        "<!DOCTYPE html><html>统一身份认证</html>",
        "<!doctype html><HTML><body>signed out</body></HTML>",
        "<!DoCtYpE hTmL><html><body>signed out</body></html>",
        "<HTML><body>signed out</body></HTML>",
        "<HtMl><body>signed out</body></HtMl>",
    ] {
        let activate = "https://uc.buaa.edu.cn/api/login?target=https%3A%2F%2Fuc.buaa.edu.cn%2F%23%2Fuser%2Flogin";
        let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
        let transport = MockTransport::with_sso_checks([
            ExpectedRequest::new(HttpMethod::Get, userinfo, response(200, userinfo, body)),
            ExpectedRequest::new(
                HttpMethod::Get,
                activate,
                response(200, activate, Vec::new()),
            ),
            ExpectedRequest::new(HttpMethod::Get, userinfo, response(200, userinfo, body)),
            ExpectedRequest::new(
                HttpMethod::Get,
                status,
                response(
                    200,
                    status,
                    r#"{"code":0,"data":{"username":"fixture-user","schoolid":"TEST-0001"}}"#,
                ),
            ),
        ]);
        let session_dir7 = ubaa_test_support::test_temp_dir("sessions").unwrap();
        let store = persisted_store(&session_dir7);
        let client = {
            let http = transport;
            let client =
                ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                    .unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
            client
        };
        let error = client.get_user_info().await.unwrap_err();
        assert_eq!(error.error.code, ErrorCode::ParseError);
        assert!(store.load_dual().unwrap().is_some());
    }

    let session_dir8 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let logout_store = persisted_store(&session_dir8);
    let logout_client = {
        let http = MockTransport::with_sso_checks([]);
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            logout_store.clone(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    logout_client.logout().await.unwrap();
    assert!(logout_store.load_dual().unwrap().is_none());
}

#[tokio::test]
async fn timeout_error_is_preserved_without_clearing_persisted_session() {
    let session_dir9 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = persisted_store(&session_dir9);
    let client = {
        let http = TimeoutTransport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let error = client.auth_status().await.unwrap().routes[0]
        .error
        .clone()
        .unwrap();
    assert_eq!(error.code, "timeout");
    assert!(store.load_dual().unwrap().is_some());
}

#[derive(Clone)]
struct TimeoutTransport;

#[async_trait]
impl HttpTransport for TimeoutTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        Err(UbaaError::new(
            ErrorCode::Timeout,
            ErrorKind::Network,
            true,
            "fixture timeout",
        ))
    }
}
