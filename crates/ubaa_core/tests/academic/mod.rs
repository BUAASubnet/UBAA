const PORTAL_READY: &str = r#"{"code":"0","datas":{"userId":"synthetic-user"}}"#;

use ubaa_core::facade::testing::{
    ExpectedRequest, HttpMethod, HttpRequest, HttpResponse, MockTransport, to_webvpn_url,
};
use ubaa_core::facade::{ConnectionMode, ErrorCode, NetworkState, RoutePolicy, UbaaClient};

use crate::common::{expected_get, redirect_from, response, session_store, session_store_for};

const CURRENT_USER_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/currentUser.do";
const AAS_LOGIN: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp";
const AAS_VERIFY: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp";
const TERMS_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/schoolCalendars.do";
const WEEKS_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/getTermWeeks.do";
const WEEK_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/getMyScheduleDetail.do";
const TODAY_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/teachingSchedule/detail.do";
const EXAM_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/exams.do";
const GRADES_URL: &str = "https://app.buaa.edu.cn/buaascore/wap/default/index";
const CLASSROOM_URL: &str = "https://app.buaa.edu.cn/buaafreeclass/wap/default/search1";
const CLASSROOM_SYNC_URL: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fapp.buaa.edu.cn%2Fa_buaa%2Fapi%2Fcas%2Findex%3Fredirect%3Dhttps%253A%252F%252Fapp.buaa.edu.cn%252Fsite%252FclassRoomQuery%252Findex%26from%3Dwap%26login_from%3D&noAutoRedirect=1";

#[tokio::test]
async fn 校外自动课表直连使用快速入口且显式直连使用普通入口() {
    use ubaa_core::facade::testing::TestProbe;

    for (policy, expected_fast) in [(RoutePolicy::Auto, true), (RoutePolicy::Direct, false)] {
        let direct = academic_transport(
            false,
            [
                expected_get(CURRENT_USER_URL, PORTAL_READY),
                expected_get(TERMS_URL, readonly_fixture!("schedule-terms.json")),
            ],
        );
        let webvpn = MockTransport::new([]);
        let route_config = match policy {
            ubaa_core::facade::RoutePolicy::Direct => {
                Some(ubaa_core::facade::ConnectionMode::Direct)
            }
            ubaa_core::facade::RoutePolicy::WebVpn => {
                Some(ubaa_core::facade::ConnectionMode::WebVpn)
            }
            ubaa_core::facade::RoutePolicy::Auto => None,
        };
        let root = ubaa_test_support::test_temp_dir("ubaa-fast-connect").unwrap();
        let store = session_store(&root);
        let client = UbaaClient::with_routing(
            direct.clone(),
            webvpn.clone(),
            store,
            route_config,
            TestProbe::Fixed(NetworkState::OffCampus),
        )
        .unwrap();

        let outcome = client.schedule_terms().await.unwrap();
        assert_eq!(outcome.data.len(), 1);
        assert_eq!(outcome.resolution.mode, ConnectionMode::Direct);
        direct.assert_exhausted().unwrap();
        assert_eq!(webvpn.requests().unwrap(), [] as [HttpRequest; 0]);
        let fast = direct.fast_connect_requests().unwrap();
        assert_eq!(
            fast.iter()
                .map(|request| request.url.as_str())
                .filter(|url| [CURRENT_USER_URL, TERMS_URL].contains(url))
                .collect::<Vec<_>>(),
            if expected_fast {
                vec![CURRENT_USER_URL, TERMS_URL]
            } else {
                vec![]
            }
        );
    }
}

#[tokio::test]
async fn schedule_and_exam_use_verified_requests_and_sanitized_fixtures() {
    let current_user = CURRENT_USER_URL;
    let terms_url = TERMS_URL;
    let weeks_url = format!("{WEEKS_URL}?termCode=2025-2026-1");
    let weekly_schedule_url = WEEK_URL;
    let today_url = format!("{TODAY_URL}?rq={}&lxdm=student", shanghai_date());
    let exam_url = format!("{EXAM_URL}?termCode=2025-2026-1");
    let transport = academic_transport(
        false,
        [
            expected_get(current_user, PORTAL_READY),
            expected_get(terms_url, readonly_fixture!("schedule-terms.json")),
            expected_get(current_user, PORTAL_READY),
            expected_get(&weeks_url, readonly_fixture!("schedule-weeks.json")),
            expected_get(current_user, PORTAL_READY),
            ExpectedRequest::new(
                HttpMethod::Post,
                weekly_schedule_url,
                response(
                    200,
                    weekly_schedule_url,
                    readonly_fixture!("schedule-week.json"),
                ),
            ),
            expected_get(current_user, PORTAL_READY),
            expected_get(&today_url, readonly_fixture!("schedule-today.json")),
            expected_get(current_user, PORTAL_READY),
            expected_get(&exam_url, readonly_fixture!("exam.json")),
        ],
    );
    let observed = transport.clone();
    let session_dir1 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store(&session_dir1),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    assert_eq!(client.schedule_terms().await.unwrap().data.len(), 1);
    assert_eq!(
        client
            .schedule_weeks("2025-2026-1")
            .await
            .unwrap()
            .data
            .len(),
        1
    );
    assert_eq!(
        client
            .schedule_week("2025-2026-1", 1)
            .await
            .unwrap()
            .data
            .arranged_list
            .len(),
        1
    );
    assert_eq!(client.schedule_today().await.unwrap().data.len(), 1);
    assert_eq!(
        client
            .exam_arrangement("2025-2026-1")
            .await
            .unwrap()
            .data
            .arranged
            .len(),
        1
    );

    observed.assert_exhausted().unwrap();
    let requests = business_requests(&observed);
    for index in [1, 3, 5, 7] {
        assert_eq!(
            requests[index].headers.get("Referer").map(String::as_str),
            Some("https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.html")
        );
        assert_eq!(
            requests[index]
                .headers
                .get("X-Requested-With")
                .map(String::as_str),
            Some("XMLHttpRequest")
        );
    }
    assert_eq!(
        requests[9].headers.get("Referer").map(String::as_str),
        Some("https://byxt.buaa.edu.cn/jwapp/sys/homeapp/home/index.html")
    );
    assert_eq!(
        String::from_utf8(requests[5].body.clone()).unwrap(),
        "termCode=2025-2026-1&type=week&week=1"
    );
    assert_eq!(
        requests[5].headers.get("Content-Type").map(String::as_str),
        Some("application/x-www-form-urlencoded")
    );
}

#[tokio::test]
async fn schedule_activates_aas_after_the_portal_probe_requires_sso() {
    let current_user = CURRENT_USER_URL;
    let terms = TERMS_URL;
    let transport = academic_transport(
        false,
        [
            ExpectedRequest::new(
                HttpMethod::Get,
                current_user,
                response(
                    200,
                    "https://sso.buaa.edu.cn/login?service=fixture",
                    r#"<form><input name="execution" value="e1s1"></form>"#,
                ),
            ),
            ExpectedRequest::new(
                HttpMethod::Get,
                AAS_LOGIN,
                redirect_from(AAS_LOGIN, AAS_VERIFY),
            ),
            expected_get(AAS_VERIFY, "AAS ready"),
            expected_get(current_user, PORTAL_READY),
            expected_get(terms, readonly_fixture!("schedule-terms.json")),
        ],
    );
    let observed = transport.clone();
    let session_dir2 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store(&session_dir2),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let result = client.schedule_terms().await.expect("AAS recovery");

    assert_eq!(result.data.len(), 1);
    observed.assert_exhausted().unwrap();
}

#[tokio::test]
async fn schedule_aas_recovery_stays_on_the_webvpn_gateway() {
    let direct_current_user = CURRENT_USER_URL;
    let direct_terms = TERMS_URL;
    let current_user = to_webvpn_url(direct_current_user).unwrap();
    let terms = to_webvpn_url(direct_terms).unwrap();
    let aas_login = to_webvpn_url(AAS_LOGIN).unwrap();
    let aas_verify = to_webvpn_url(AAS_VERIFY).unwrap();
    let transport = academic_transport(
        true,
        [
            ExpectedRequest::new(
                HttpMethod::Get,
                &current_user,
                response(
                    200,
                    &to_webvpn_url("https://sso.buaa.edu.cn/login?service=fixture").unwrap(),
                    r#"<form><input name="execution" value="e1s1"></form>"#,
                ),
            ),
            ExpectedRequest::new(
                HttpMethod::Get,
                &aas_login,
                redirect_from(&aas_login, AAS_VERIFY),
            ),
            expected_get(&aas_verify, "AAS ready"),
            expected_get(&current_user, PORTAL_READY),
            expected_get(&terms, readonly_fixture!("schedule-terms.json")),
        ],
    );
    let observed = transport.clone();
    let session_dir3 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_for(
                &session_dir3,
                ConnectionMode::WebVpn,
                "webvpn-aas-recovery-fixture",
            ),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        client
    };

    let result = client.schedule_terms().await.expect("WebVPN AAS recovery");

    assert_eq!(result.data.len(), 1);
    observed.assert_exhausted().unwrap();
    assert!(
        observed
            .requests()
            .unwrap()
            .iter()
            .all(|request| request.url.starts_with("https://d.buaa.edu.cn/"))
    );
}

#[tokio::test]
async fn grades_use_verified_activation_form_and_sanitized_fixture() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let vpn = route == ConnectionMode::WebVpn;
        let target = if vpn {
            to_webvpn_url(GRADES_URL).unwrap()
        } else {
            GRADES_URL.to_owned()
        };
        let url = target.as_str();
        let transport = academic_transport(
            vpn,
            [
                expected_get(url, readonly_fixture!("grades-page.html")),
                ExpectedRequest::new(
                    HttpMethod::Post,
                    url,
                    response(200, url, readonly_fixture!("grades.json")),
                ),
            ],
        );
        let observed = transport.clone();
        let session_dir4 = ubaa_test_support::test_temp_dir("sessions").unwrap();
        let client = {
            let http = transport;
            let client = ubaa_core::facade::UbaaClient::with_transports(
                http.clone(),
                http,
                session_store_for(&session_dir4, route, "grades-fixture"),
            )
            .unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(route));
            client
        };

        let result = client.grades("2025-2026-1").await.unwrap();

        assert_eq!(result.data.grades.len(), 1);
        assert_eq!(
            result.data.grades[0].course_name.as_deref(),
            Some("Fixture Course")
        );
        assert_eq!(result.data.grades[0].score.as_deref(), Some("95"));
        observed.assert_exhausted().unwrap();
        let requests = business_requests(&observed);
        assert_eq!(requests[0].method, HttpMethod::Get);
        assert_eq!(requests[1].method, HttpMethod::Post);
        assert_eq!(
            String::from_utf8(requests[1].body.clone()).unwrap(),
            "xq=1&year=2025-2026"
        );
        assert_eq!(
            requests[1]
                .headers
                .get("X-Requested-With")
                .map(String::as_str),
            Some("XMLHttpRequest")
        );
        assert_eq!(
            requests[1].headers.get("Referer").map(String::as_str),
            Some(url)
        );
    }
}

#[tokio::test]
async fn readonly_sso_final_url_is_classified_as_authentication_required() {
    let sync_url = CLASSROOM_SYNC_URL;
    let query_url = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let transport = MockTransport::new([
        expected_get(sync_url, ""),
        ExpectedRequest::new(
            HttpMethod::Get,
            &query_url,
            HttpResponse::new(
                200,
                "https://sso.buaa.edu.cn/login?service=fixture",
                Vec::new(),
            ),
        ),
        ExpectedRequest::expired_sso(ConnectionMode::Direct),
    ]);
    let session_dir5 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store(&session_dir5),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .classroom_search(1, "2026-04-20")
        .await
        .expect_err("SSO final URL must not be parsed as a business response");

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
}

#[tokio::test]
async fn readonly_input_validation_rejects_blank_terms_and_invalid_dates_before_network() {
    let transport = MockTransport::new([]);
    let session_dir6 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store(&session_dir6),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let term_error = client
        .schedule_weeks("  ")
        .await
        .expect_err("blank term must be rejected locally");
    assert_eq!(term_error.error.code, ErrorCode::InvalidInput);

    for error in [
        client.schedule_week("20261", 0).await.unwrap_err(),
        client.exam_arrangement(" ").await.unwrap_err(),
        client.grades("20264").await.unwrap_err(),
        client.scan_schedule_import(" ").await.unwrap_err(),
    ] {
        assert_eq!(error.error.code, ErrorCode::InvalidInput);
    }

    let date_error = client
        .classroom_search(1, "2026-ab-31")
        .await
        .expect_err("non-numeric date must be rejected locally");
    assert_eq!(date_error.error.code, ErrorCode::InvalidInput);

    let impossible_date = client
        .classroom_search(1, "2026-02-30")
        .await
        .expect_err("impossible calendar date must be rejected locally");
    assert_eq!(impossible_date.error.code, ErrorCode::InvalidInput);
}

#[tokio::test]
async fn webvpn_readonly_requests_and_referers_stay_on_gateway_route() {
    let current_user = to_webvpn_url(CURRENT_USER_URL).unwrap();
    let terms = to_webvpn_url(TERMS_URL).unwrap();
    let schedule_referer =
        to_webvpn_url("https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.html").unwrap();
    let schedule_transport = academic_transport(
        true,
        [
            expected_get(&current_user, PORTAL_READY),
            expected_get(&terms, readonly_fixture!("schedule-terms.json")),
        ],
    );
    let schedule_observed = schedule_transport.clone();
    let session_dir7 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let schedule_client = {
        let http = schedule_transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_for(
                &session_dir7,
                ConnectionMode::WebVpn,
                "webvpn-schedule-fixture",
            ),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        client
    };
    schedule_client.schedule_terms().await.unwrap();
    schedule_observed.assert_exhausted().unwrap();
    for request in schedule_observed.requests().unwrap() {
        assert!(request.url.starts_with("https://d.buaa.edu.cn/"));
    }
    assert_eq!(
        business_requests(&schedule_observed)[0]
            .headers
            .get("Referer")
            .map(String::as_str),
        Some(schedule_referer.as_str())
    );
    assert_eq!(
        business_requests(&schedule_observed)[1]
            .headers
            .get("Referer")
            .map(String::as_str),
        Some(schedule_referer.as_str())
    );
}
fn shanghai_date() -> String {
    let seconds = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_secs()
        + 8 * 60 * 60;
    let z = i64::try_from(seconds / 86_400).unwrap() + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let mut year = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = mp + if mp < 10 { 3 } else { -9 };
    year += i64::from(month <= 2);
    format!("{year:04}-{month:02}-{day:02}")
}

fn academic_transport(
    webvpn: bool,
    expected: impl IntoIterator<Item = ExpectedRequest>,
) -> MockTransport {
    let steps: Vec<_> = expected.into_iter().collect();
    let direct = "https://it.buaa.edu.cn/personal/frontend/data/info";
    let url = if webvpn {
        to_webvpn_url(direct).unwrap()
    } else {
        direct.into()
    };
    let identity = expected_get(
        &url,
        r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#,
    );
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let status = if webvpn {
        to_webvpn_url(status).unwrap()
    } else {
        status.into()
    };
    let owner = expected_get(
        &status,
        include_str!("../../../../fixtures/auth/userinfo-success.json"),
    );
    MockTransport::with_sso_checks([owner, identity].into_iter().chain(steps))
}
fn business_requests(transport: &MockTransport) -> Vec<ubaa_core::facade::testing::HttpRequest> {
    transport
        .requests()
        .unwrap()
        .into_iter()
        .skip_while(|r| !r.url.contains("/personal/frontend/data/info"))
        .skip(1)
        .collect()
}

fn verified_portal() -> ExpectedRequest {
    let mut ready = response(200, CURRENT_USER_URL, PORTAL_READY);
    ready.headers.insert(
        "Set-Cookie".into(),
        vec!["JSESSIONID=synthetic; Path=/jwapp; Secure".into()],
    );
    ExpectedRequest::new(HttpMethod::Get, CURRENT_USER_URL, ready)
}

#[tokio::test]
async fn 四路并发课表只探测一次本科门户() {
    use ubaa_core::facade::testing::HttpTransport;
    #[derive(Clone)]
    struct PortalTransport(MockTransport);
    #[async_trait::async_trait]
    impl HttpTransport for PortalTransport {
        async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            if request.url == CURRENT_USER_URL {
                tokio::task::yield_now().await;
            }
            self.0.execute(request).await
        }
    }
    let terms = expected_get(TERMS_URL, readonly_fixture!("schedule-terms.json"));
    let mock = academic_transport(
        false,
        std::iter::once(verified_portal()).chain(std::iter::repeat_n(terms, 4)),
    );
    let root = ubaa_test_support::test_temp_dir("byxt_shared").unwrap();
    let transport = PortalTransport(mock.clone());
    let client =
        UbaaClient::with_transports(transport.clone(), transport, session_store(&root)).unwrap();
    ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    let results = futures_util::future::join_all((0..4).map(|_| client.schedule_terms())).await;
    assert_eq!(
        business_requests(&mock)
            .iter()
            .filter(|request| request.url == CURRENT_USER_URL)
            .count(),
        1
    );
    for result in results {
        assert_eq!(result.unwrap().data.len(), 1);
    }
    mock.assert_exhausted().unwrap();
}

#[tokio::test]
async fn 门户租约内课表返回401时重新激活并重放一次() {
    let transport = academic_transport(
        false,
        [
            verified_portal(),
            expected_get(TERMS_URL, readonly_fixture!("schedule-terms.json")),
            ExpectedRequest::new(HttpMethod::Get, TERMS_URL, response(401, TERMS_URL, "")),
            ExpectedRequest::new(
                HttpMethod::Get,
                CURRENT_USER_URL,
                response(401, CURRENT_USER_URL, ""),
            ),
            ExpectedRequest::new(
                HttpMethod::Get,
                AAS_LOGIN,
                redirect_from(AAS_LOGIN, AAS_VERIFY),
            ),
            expected_get(AAS_VERIFY, "AAS ready"),
            verified_portal(),
            expected_get(TERMS_URL, readonly_fixture!("schedule-terms.json")),
        ],
    );
    let root = ubaa_test_support::test_temp_dir("byxt_expired").unwrap();
    let client =
        UbaaClient::with_transports(transport.clone(), transport.clone(), session_store(&root))
            .unwrap();
    ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    for _ in 0..2 {
        assert_eq!(client.schedule_terms().await.unwrap().data.len(), 1);
    }
    transport.assert_exhausted().unwrap();
}

#[tokio::test]
async fn 四路并发课表同一租约返回401只重新探测一次门户() {
    use std::sync::Arc;
    use tokio::sync::Barrier;
    use ubaa_core::facade::testing::HttpTransport;

    #[derive(Clone)]
    struct ExpiringPortal(MockTransport, Arc<Barrier>);
    #[async_trait::async_trait]
    impl HttpTransport for ExpiringPortal {
        async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            let response = self.0.execute(request).await?;
            if response.status == 401 {
                self.1.wait().await;
            }
            Ok(response)
        }
    }

    let terms = expected_get(TERMS_URL, readonly_fixture!("schedule-terms.json"));
    let expired = ExpectedRequest::new(HttpMethod::Get, TERMS_URL, response(401, TERMS_URL, ""));
    let mock = academic_transport(
        false,
        [verified_portal(), terms.clone()]
            .into_iter()
            .chain(std::iter::repeat_n(expired, 4))
            .chain([verified_portal()])
            .chain(std::iter::repeat_n(terms, 4)),
    );
    let root = ubaa_test_support::test_temp_dir("byxt_concurrent_expiry").unwrap();
    let transport = ExpiringPortal(mock.clone(), Arc::new(Barrier::new(4)));
    let client =
        UbaaClient::with_transports(transport.clone(), transport, session_store(&root)).unwrap();
    ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    client.schedule_terms().await.unwrap();
    let results = tokio::time::timeout(
        std::time::Duration::from_secs(5),
        futures_util::future::join_all((0..4).map(|_| client.schedule_terms())),
    )
    .await
    .unwrap();
    assert_eq!(
        business_requests(&mock)
            .iter()
            .filter(|r| r.url == CURRENT_USER_URL)
            .count(),
        2
    );
    for result in results {
        assert_eq!(result.unwrap().data.len(), 1);
    }
    mock.assert_exhausted().unwrap();
}
