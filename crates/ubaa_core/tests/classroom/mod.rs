use ubaa_core::facade::testing::{ExpectedRequest, HttpMethod, MockTransport, to_webvpn_url};
use ubaa_core::facade::{ConnectionMode, ErrorCode, LoginInput, SecretValue};

use crate::common::{expected_get, redirect_from, response, session_store, session_store_for};

const FROZEN_CLASSROOM_USER_AGENT: &str = "Mozilla/5.0 (Linux; Android 16; 24031PN0DC Build/BP2A.250605.031.A3; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/138.0.7204.180 Mobile Safari/537.36 XWEB/1380275 MMWEBSDK/20230806 MMWEBID/4102 wxworklocal/3.2.200 wwlocal/3.2.200 wxwork/4.0.0 appname/wxworklocal-customized wxworklocal-device-code/195ef5586d7d3c2808fcbea32d77c0d4 MicroMessenger/7.0.1 appScheme/wxworklocalcustomized Language/zh_CN ColorScheme/Light WXWorklocalClientType/Android Brand/xiaomi";
const CLASSROOM_URL: &str = "https://app.buaa.edu.cn/buaafreeclass/wap/default/search1";
const DETAIL_URL: &str = "https://app.buaa.edu.cn/buaafreeclass/wap/default/detail?id=room-1&date=2026-12-31&xqid=1&floorid=floor-1";
const EXPIRED: &str = r#"{"e":10013,"m":"用户信息已失效,请重新进入页面","d":{"login_url":"https://app.buaa.edu.cn/uc/wap/login"}}"#;
const CLASSROOM_SYNC_URL: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fapp.buaa.edu.cn%2Fa_buaa%2Fapi%2Fcas%2Findex%3Fredirect%3Dhttps%253A%252F%252Fapp.buaa.edu.cn%252Fsite%252FclassRoomQuery%252Findex%26from%3Dwap%26login_from%3D&noAutoRedirect=1";

#[tokio::test]
async fn direct_and_webvpn_classroom_sync_state_is_route_local() {
    let direct_sync = CLASSROOM_SYNC_URL;
    let direct_query = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let webvpn_sync = to_webvpn_url(direct_sync).unwrap();
    let webvpn_query = to_webvpn_url(&direct_query).unwrap();
    let webvpn_detail = to_webvpn_url(DETAIL_URL).unwrap();
    let direct_transport = MockTransport::with_sso_checks([
        expected_get(direct_sync, ""),
        expected_get(&direct_query, readonly_fixture!("classroom.json")),
        expected_get(DETAIL_URL, readonly_fixture!("classroom-detail.json")),
    ]);
    let webvpn_transport = MockTransport::with_sso_checks([
        expected_get(&webvpn_sync, ""),
        expected_get(&webvpn_detail, readonly_fixture!("classroom-detail.json")),
        expected_get(&webvpn_query, readonly_fixture!("classroom.json")),
    ]);
    let direct_observed = direct_transport.clone();
    let webvpn_observed = webvpn_transport.clone();
    let session_dir1 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let direct = {
        let http = direct_transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_for(&session_dir1, ConnectionMode::Direct, "direct-route-state"),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };
    let session_dir2 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let webvpn = {
        let http = webvpn_transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store_for(&session_dir2, ConnectionMode::WebVpn, "webvpn-route-state"),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        client
    };

    direct.classroom_search(1, "2026-04-20").await.unwrap();
    let via_vpn = webvpn
        .classroom_detail(1, "floor-1", "room-1", "2026-12-31")
        .await
        .unwrap();
    let detail = direct
        .classroom_detail(1, "floor-1", "room-1", "2026-12-31")
        .await
        .unwrap();
    assert_eq!(detail.data.sessions.len(), 3);
    assert_eq!(via_vpn.data, detail.data);
    webvpn.classroom_search(1, "2026-04-20").await.unwrap();

    direct_observed.assert_exhausted().unwrap();
    webvpn_observed.assert_exhausted().unwrap();
    let direct_requests = direct_observed.requests().unwrap();
    let requests = webvpn_observed.requests().unwrap();
    for pair in [&direct_requests, &requests] {
        for header in ["Referer", "User-Agent", "Accept", "X-Requested-With"] {
            assert_eq!(pair[1].headers[header], pair[2].headers[header]);
        }
    }
    assert!(
        requests
            .iter()
            .all(|request| request.url.starts_with("https://d.buaa.edu.cn/"))
    );
    assert_eq!(
        requests[1].headers["Referer"],
        to_webvpn_url("https://app.buaa.edu.cn/site/classRoomQuery/index").unwrap()
    );
    assert_eq!(
        direct_observed
            .requests()
            .unwrap()
            .iter()
            .filter(|request| request.url == direct_sync)
            .count(),
        1
    );
    assert_eq!(
        webvpn_observed
            .requests()
            .unwrap()
            .iter()
            .filter(|request| request.url == webvpn_sync)
            .count(),
        1
    );
}

#[tokio::test]
async fn successful_login_replacement_clears_classroom_sync_state() {
    let sync = CLASSROOM_SYNC_URL;
    let query = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let login = "https://sso.buaa.edu.cn/login";
    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let profile = r#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#;
    let transport = MockTransport::with_sso_checks([
        expected_get(sync, ""),
        expected_get(&query, readonly_fixture!("classroom.json")),
        ExpectedRequest::new(
            HttpMethod::Get,
            login,
            redirect_from(login, "/already-authenticated"),
        ),
        ExpectedRequest::new(HttpMethod::Get, status, response(200, status, profile)),
        expected_get(sync, ""),
        expected_get(&query, readonly_fixture!("classroom.json")),
    ]);
    let observed = transport.clone();
    let session_dir3 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http,
            ubaa_core::facade::testing::MockTransport::new([]),
            session_store(&session_dir3),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    client.classroom_search(1, "2026-04-20").await.unwrap();
    client
        .login_required_route(
            ConnectionMode::Direct,
            LoginInput {
                username: "fixture-user".into(),
                password: SecretValue::new("fixture-password"),
            },
        )
        .await
        .unwrap();
    client.classroom_search(1, "2026-04-20").await.unwrap();

    observed.assert_exhausted().unwrap();
    assert_eq!(
        observed
            .requests()
            .unwrap()
            .iter()
            .filter(|request| request.url == sync)
            .count(),
        2,
        "a successful session replacement must force a new Classroom sync"
    );
}

#[tokio::test]
async fn classroom_uses_verified_sync_headers_and_sanitized_fixture() {
    let sync_url = CLASSROOM_SYNC_URL;
    let query_url = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let transport = MockTransport::with_sso_checks([
        expected_get(sync_url, ""),
        expected_get(&query_url, readonly_fixture!("classroom.json")),
        expected_get(&query_url, readonly_fixture!("classroom.json")),
    ]);
    let observed = transport.clone();
    let session_dir4 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let client = {
        let http = transport;
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http,
            session_store(&session_dir4),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let result = client.classroom_search(1, "2026-04-20").await.unwrap();
    let repeated = client.classroom_search(1, "2026-04-20").await.unwrap();

    assert_eq!(result.data.floors["Main"][0].name, "Fixture Room");
    assert_eq!(repeated.data.floors["Main"][0].name, "Fixture Room");
    observed.assert_exhausted().unwrap();
    let requests = observed.requests().unwrap();
    assert_eq!(requests.len(), 3, "one client synchronizes its route once");
    assert_eq!(
        requests[0].headers.get("User-Agent").map(String::as_str),
        Some(FROZEN_CLASSROOM_USER_AGENT)
    );
    assert_eq!(
        requests[1].headers.get("User-Agent").map(String::as_str),
        Some(FROZEN_CLASSROOM_USER_AGENT)
    );
    assert_eq!(
        requests[1]
            .headers
            .get("X-Requested-With")
            .map(String::as_str),
        Some("XMLHttpRequest")
    );
    assert_eq!(
        requests[1].headers.get("Accept").map(String::as_str),
        Some("application/json, text/javascript, */*; q=0.01")
    );
    assert_eq!(
        requests[1].headers.get("Referer").map(String::as_str),
        Some("https://app.buaa.edu.cn/site/classRoomQuery/index")
    );
}

#[tokio::test]
async fn classroom_sync_failure_is_best_effort_and_retried_later() {
    let sync_url = CLASSROOM_SYNC_URL;
    let query_url = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let transport = MockTransport::with_sso_checks([
        ExpectedRequest::new(HttpMethod::Get, sync_url, response(503, sync_url, "")),
        expected_get(&query_url, readonly_fixture!("classroom.json")),
        expected_get(sync_url, ""),
        expected_get(&query_url, readonly_fixture!("classroom.json")),
    ]);
    let observed = transport.clone();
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

    client.classroom_search(1, "2026-04-20").await.unwrap();
    client.classroom_search(1, "2026-04-20").await.unwrap();

    observed.assert_exhausted().unwrap();
    assert_eq!(
        observed
            .requests()
            .unwrap()
            .iter()
            .filter(|request| request.url == sync_url)
            .count(),
        2,
        "a failed synchronization must remain retryable"
    );
}

#[tokio::test]
async fn classroom_query_does_not_follow_sso_redirect_and_clears_the_route_session() {
    let sync_url = CLASSROOM_SYNC_URL;
    let query_url = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    let transport = MockTransport::with_sso_checks([
        expected_get(sync_url, ""),
        ExpectedRequest::new(
            HttpMethod::Get,
            &query_url,
            redirect_from(
                &query_url,
                "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fapp.buaa.edu.cn",
            ),
        ),
        ExpectedRequest::expired_sso(ConnectionMode::Direct),
    ]);
    let observed = transport.clone();
    let session_dir6 = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = session_store(&session_dir6);
    let client = {
        let http = transport;
        let client =
            ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        client
    };

    let error = client
        .classroom_search(1, "2026-04-20")
        .await
        .expect_err("raw SSO Location must invalidate the selected route");

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(
        observed
            .requests()
            .unwrap()
            .iter()
            .filter(|request| request.url == query_url)
            .count(),
        1,
        "query is sent once"
    );
    observed.assert_exhausted().unwrap();
    assert!(store.routes().unwrap().is_none());
}

#[tokio::test]
async fn classroom_unauthorized_login_html_and_10013_clear_the_route_session() {
    let sync_url = CLASSROOM_SYNC_URL;
    let query_url = format!("{CLASSROOM_URL}?xqid=1&floorid=&date=2026-04-20");
    for query_response in [
        response(401, &query_url, ""),
        response(200, &query_url, EXPIRED),
        response(
            200,
            &query_url,
            "<!DOCTYPE html><html><input name=\"execution\"><title>fixture</title></html>",
        ),
    ] {
        let transport = MockTransport::with_sso_checks([
            expected_get(sync_url, ""),
            ExpectedRequest::new(HttpMethod::Get, &query_url, query_response),
            ExpectedRequest::expired_sso(ConnectionMode::Direct),
        ]);
        let session_dir7 = ubaa_test_support::test_temp_dir("sessions").unwrap();
        let store = session_store(&session_dir7);
        let client = {
            let http = transport;
            let client =
                ubaa_core::facade::UbaaClient::with_transports(http.clone(), http, store.clone())
                    .unwrap();
            ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
            client
        };

        let error = client
            .classroom_search(1, "2026-04-20")
            .await
            .expect_err("explicit classroom expiry must invalidate the selected route");

        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert!(store.routes().unwrap().is_none());
    }
}

#[tokio::test]
async fn 教室详情遇到失效码或认证跳转时清除当前路线会话() {
    for expired in [
        response(200, DETAIL_URL, EXPIRED),
        redirect_from(DETAIL_URL, "https://sso.buaa.edu.cn/login"),
    ] {
        let http = MockTransport::with_sso_checks([
            expected_get(CLASSROOM_SYNC_URL, ""),
            ExpectedRequest::new(HttpMethod::Get, DETAIL_URL, expired),
            ExpectedRequest::expired_sso(ConnectionMode::Direct),
        ]);
        let root = ubaa_test_support::test_temp_dir("sessions").unwrap();
        let store = session_store(&root);
        let client = ubaa_core::facade::UbaaClient::with_transports(
            http.clone(),
            http.clone(),
            store.clone(),
        )
        .unwrap();
        ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        let error = client
            .classroom_detail(1, "floor-1", "room-1", "2026-12-31")
            .await
            .unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        http.assert_exhausted().unwrap();
        assert!(store.routes().unwrap().is_none());
    }
}

#[tokio::test]
async fn 同一客户端双路线详情同步隔离且单路线失效不影响另一路线() {
    let webvpn_sync = to_webvpn_url(CLASSROOM_SYNC_URL).unwrap();
    let webvpn_detail = to_webvpn_url(DETAIL_URL).unwrap();
    let direct_http = MockTransport::with_sso_checks([
        expected_get(CLASSROOM_SYNC_URL, ""),
        ExpectedRequest::new(
            HttpMethod::Get,
            DETAIL_URL,
            response(200, DETAIL_URL, EXPIRED),
        ),
        ExpectedRequest::expired_sso(ConnectionMode::Direct),
    ]);
    let webvpn_http = MockTransport::with_sso_checks([
        expected_get(&webvpn_sync, ""),
        expected_get(&webvpn_detail, readonly_fixture!("classroom-detail.json")),
    ]);
    let root = ubaa_test_support::test_temp_dir("sessions").unwrap();
    let store = ubaa_core::facade::testing::EncryptedFileSessionStore::fixture(&root).unwrap();
    let direct_slot = ubaa_core::facade::testing::RouteSessionSnapshot {
        cookies: vec![ubaa_core::facade::testing::StoredCookie::fixture(
            "SID", "direct",
        )],
        authenticated_at: 1,
        last_activity: 2,
    };
    let webvpn_slot = ubaa_core::facade::testing::RouteSessionSnapshot {
        cookies: vec![ubaa_core::facade::testing::StoredCookie::fixture(
            "SID", "webvpn",
        )],
        authenticated_at: 1,
        last_activity: 2,
    };
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(direct_slot),
            Some(webvpn_slot),
        ))
        .unwrap();
    let client = ubaa_core::facade::UbaaClient::with_transports(
        direct_http.clone(),
        webvpn_http.clone(),
        store.clone(),
    )
    .unwrap();

    ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    let error = client
        .classroom_detail(1, "floor-1", "room-1", "2026-12-31")
        .await
        .unwrap_err();
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);

    ubaa_core::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let detail = client
        .classroom_detail(1, "floor-1", "room-1", "2026-12-31")
        .await
        .unwrap();
    assert_eq!(detail.data.room_name, "Fixture Room");
    direct_http.assert_exhausted().unwrap();
    webvpn_http.assert_exhausted().unwrap();
}
