use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteSessionSnapshot,
    RouteSessions, StoredCookie,
};
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, ErrorKind, LoginInput, Result, SecretValue, UbaaClient, UbaaError,
};

use super::JUDGE_LOGIN_URL;
use crate::common::{SpocTransport, redirect_from, response, session_store_with};

const UC_STATUS_URL: &str = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
#[derive(Clone)]
struct JudgeRetryTransport {
    course_requests: Arc<AtomicUsize>,
    activation_requests: Arc<AtomicUsize>,
    replace_on_status: Option<ubaa_core::facade::testing::EncryptedFileSessionStore>,
    status_requests: Arc<AtomicUsize>,
    status_response: Option<HttpResponse>,
    successful_attempt: Option<usize>,
}

impl JudgeRetryTransport {
    fn new(successful_attempt: Option<usize>) -> Self {
        Self::with_status(successful_attempt, None)
    }

    fn with_status(
        successful_attempt: Option<usize>,
        status_response: Option<HttpResponse>,
    ) -> Self {
        Self {
            course_requests: Arc::new(AtomicUsize::new(0)),
            activation_requests: Arc::new(AtomicUsize::new(0)),
            status_requests: Arc::new(AtomicUsize::new(0)),
            replace_on_status: None,
            status_response,
            successful_attempt,
        }
    }
}

#[async_trait]
impl HttpTransport for JudgeRetryTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        if request.url == JUDGE_LOGIN_URL {
            self.activation_requests.fetch_add(1, Ordering::SeqCst);
            return Ok(redirect_from(&request.url, "https://judge.buaa.edu.cn/"));
        }
        if request.url == "https://judge.buaa.edu.cn/" {
            return Ok(response(200, &request.url, "judge ready"));
        }
        if request.url == "https://judge.buaa.edu.cn/courselist.jsp?courseID=0" {
            let attempt = self.course_requests.fetch_add(1, Ordering::SeqCst) + 1;
            let body = if self
                .successful_attempt
                .is_some_and(|successful_attempt| attempt >= successful_attempt)
            {
                "<html><body>no courses</body></html>"
            } else {
                r#"<form><input name="execution" value="fixture"></form>统一身份认证"#
            };
            return Ok(response(200, &request.url, body));
        }
        if request.url == UC_STATUS_URL {
            self.status_requests.fetch_add(1, Ordering::SeqCst);
            if let Some(store) = &self.replace_on_status {
                store.save_routes(&store.routes()?.unwrap())?;
            }
            return self.status_response.clone().ok_or_else(|| {
                UbaaError::new(
                    ErrorCode::InternalError,
                    ErrorKind::Internal,
                    false,
                    "unexpected Judge status request",
                )
            });
        }
        Err(UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            false,
            "unexpected Judge retry request",
        ))
    }
}

#[tokio::test]
async fn judge_business_request_allows_three_reactivations_then_succeeds() {
    let transport = JudgeRetryTransport::new(Some(4));
    let observed = transport.clone();
    let session_dir1 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_with(&session_dir1, "judge-three-reactivations-fixture"),
        )
        .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let result = client
        .judge_assignments(false)
        .await
        .expect("the fourth business attempt must succeed");

    assert_eq!(result.data.len(), 0);
    assert_eq!(observed.course_requests.load(Ordering::SeqCst), 4);
    assert_eq!(observed.activation_requests.load(Ordering::SeqCst), 4);
}

#[tokio::test]
async fn judge_business_request_stops_after_three_failed_reactivations() {
    let transport = JudgeRetryTransport::with_status(None, Some(response(503, UC_STATUS_URL, "")));
    let observed = transport.clone();
    let session_dir2 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_with(&session_dir2, "judge-reactivation-exhaustion-fixture"),
        )
        .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("the fourth failed business attempt must be terminal");

    assert_eq!(error.error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.error.retryable);
    assert_eq!(observed.course_requests.load(Ordering::SeqCst), 4);
    assert_eq!(observed.activation_requests.load(Ordering::SeqCst), 4);
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn judge_authentication_exhaustion_preserves_session_when_uc_is_valid() {
    let profile = r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#;
    let status = response(200, UC_STATUS_URL, profile);
    let transport = JudgeRetryTransport::with_status(None, Some(status));
    let observed = transport.clone();
    let session_dir3 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = session_store_with(&session_dir3, "judge-auth-valid-fixture");
    let client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("Judge auth exhaustion must remain a business failure");

    assert_eq!(error.error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.error.retryable);
    assert!(store.routes().unwrap().is_some());
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn judge_authentication_exhaustion_preserves_session_when_uc_is_unavailable() {
    let status = response(503, UC_STATUS_URL, "");
    let transport = JudgeRetryTransport::with_status(None, Some(status));
    let observed = transport.clone();
    let session_dir4 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = session_store_with(&session_dir4, "judge-auth-unavailable-fixture");
    let client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("Judge auth exhaustion must remain inconclusive when UC is unavailable");

    assert_eq!(error.error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.error.retryable);
    assert!(store.routes().unwrap().is_some());
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn judge_authentication_exhaustion_preserves_session_when_uc_json_is_malformed() {
    let status = response(200, UC_STATUS_URL, r#"{"code":0,"data": "#);
    let transport = JudgeRetryTransport::with_status(None, Some(status));
    let observed = transport.clone();
    let session_dir5 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = session_store_with(&session_dir5, "judge-auth-malformed-json-fixture");
    let client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("malformed UC JSON must remain an inconclusive business failure");

    assert_eq!(error.error.code, ErrorCode::UpstreamUnavailable);
    assert!(error.error.retryable);
    assert!(store.routes().unwrap().is_some());
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn judge_authentication_exhaustion_preserves_refresh_conflict_as_internal_error() {
    let profile = r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#;
    let status = response(200, UC_STATUS_URL, profile);
    let session_dir6 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let inner = session_store_with(&session_dir6, "judge-auth-conflict-fixture");
    let store = inner.clone();
    let mut transport = JudgeRetryTransport::with_status(None, Some(status));
    transport.replace_on_status = Some(store.clone());
    let observed = transport.clone();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store)
            .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("a session CAS conflict must escape UC arbitration");

    assert_eq!(error.error.code, ErrorCode::InternalError);
    assert_eq!(error.error.kind, ErrorKind::Internal);
    assert!(error.error.retryable);
    assert!(inner.routes().unwrap().is_some());
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
}

#[tokio::test]
async fn judge_invalid_primary_session_clears_only_the_selected_route_slot() {
    let status = response(401, UC_STATUS_URL, "");
    let direct_transport = JudgeRetryTransport::with_status(None, Some(status));
    let observed = direct_transport.clone();
    let root = std::env::temp_dir().join(format!(
        "ubaa-judge-selected-route-invalidation-{}",
        std::process::id()
    ));
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).expect("session store");
    let slot = |_mode, label| RouteSessionSnapshot {
        cookies: vec![StoredCookie::fixture("SID", label)],
        authenticated_at: 1,
        last_activity: 2,
    };
    store
        .save_routes(&RouteSessions::new(
            Some(slot(ConnectionMode::Direct, "judge-direct-fixture")),
            Some(slot(ConnectionMode::WebVpn, "judge-webvpn-fixture")),
        ))
        .expect("seed dual sessions");
    let config = Some(ubaa_core::facade::ConnectionMode::Direct);
    let client = UbaaClient::with_routing(
        direct_transport,
        JudgeRetryTransport::new(Some(4)),
        store.clone(),
        config,
        ubaa_core::facade::testing::TestProbe::Fixed(ubaa_core::facade::NetworkState::Unknown),
    )
    .expect("aggregate client");

    let error = client
        .judge_assignments(false)
        .await
        .expect_err("UC rejected Direct");

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    let persisted = store
        .routes()
        .expect("load dual sessions")
        .expect("dual sessions");
    assert!(persisted.direct().is_none());
    assert!(persisted.webvpn().is_some());
    assert_eq!(observed.status_requests.load(Ordering::SeqCst), 1);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn successful_primary_login_invalidates_route_owned_judge_caches() {
    let judge_login = JUDGE_LOGIN_URL;
    let judge_home = "https://judge.buaa.edu.cn/";
    let courses_url = "https://judge.buaa.edu.cn/courselist.jsp?courseID=0";
    let select_url = "https://judge.buaa.edu.cn/courselist.jsp?courseID=1";
    let assignments_url = "https://judge.buaa.edu.cn/assignment/index.jsp";
    let detail_url = "https://judge.buaa.edu.cn/assignment/index.jsp?assignID=101";
    let primary_login = "https://sso.buaa.edu.cn/login";
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let profile = r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#;
    let courses = r#"<a href="courselist.jsp?courseID=1">Course 1</a>"#;
    let assignments = r#"<a href="assignment/index.jsp?assignID=101">Assignment</a>"#;
    let detail = "作业满分: 10 共 1 道 作业时间: 2026-08-01 08:00 至 2026-08-31 23:00 未提交";
    let one_judge_read = || {
        [
            (judge_login.into(), redirect_from(judge_login, judge_home)),
            (judge_home.into(), response(200, judge_home, "judge ready")),
            (courses_url.into(), response(200, courses_url, courses)),
            (judge_login.into(), redirect_from(judge_login, judge_home)),
            (judge_home.into(), response(200, judge_home, "judge ready")),
            (select_url.into(), response(200, select_url, "selected")),
            (
                assignments_url.into(),
                response(200, assignments_url, assignments),
            ),
            (detail_url.into(), response(200, detail_url, detail)),
        ]
    };
    let transport = SpocTransport::new(
        one_judge_read()
            .into_iter()
            .chain([
                (
                    primary_login.into(),
                    redirect_from(primary_login, "/already-authenticated"),
                ),
                (status.into(), response(200, status, profile)),
            ])
            .chain(one_judge_read()),
    );
    let observed = transport.clone();
    let session_dir7 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http,
            ubaa_core::facade::testing::MockTransport::new([]),
            session_store_with(&session_dir7, "judge-primary-relogin-fixture"),
        )
        .expect("client");
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    client
        .judge_assignment("1", "101")
        .await
        .expect("first Judge detail");
    client
        .login_required_route(
            ConnectionMode::Direct,
            LoginInput {
                username: "fixture-user".into(),
                password: SecretValue::new("fixture-password"),
            },
        )
        .await
        .expect("primary relogin");
    client
        .judge_assignment("1", "101")
        .await
        .expect("Judge detail after relogin");

    observed.assert_exhausted();
    assert_eq!(
        observed
            .requests()
            .iter()
            .filter(|request| request.url == courses_url)
            .count(),
        2,
        "a successful primary relogin must clear Judge list caches"
    );
    assert_eq!(
        observed
            .requests()
            .iter()
            .filter(|request| request.url == detail_url)
            .count(),
        2,
        "a successful primary relogin must clear Judge detail caches"
    );
}
