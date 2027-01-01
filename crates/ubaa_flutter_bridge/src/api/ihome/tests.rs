use super::BridgeClient;
use crate::api::client::BridgeErrorCode;
use crate::api::mirrors::{IhomeCreateAppealRequest, IhomeReaction, IhomeSubmitEvaluationRequest};
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::testing::{EncryptedFileSessionStore, MockTransport, TestProbe};
use ubaa_test_support::test_temp_dir;

#[tokio::test]
async fn 原路线已变化时发送前拒绝且保留实际路线() {
    use crate::api::mirrors::ConnectionMode::{Direct, WebVpn};
    for (policy, expected, actual) in [("direct", WebVpn, Direct), ("webvpn", Direct, WebVpn)] {
        let root = test_temp_dir("ihome_route").unwrap();
        let transport = MockTransport::new([]);
        let client = BridgeClient::from_core(
            UbaaClient::with_routing(
                transport.clone(),
                transport.clone(),
                EncryptedFileSessionStore::fixture(root.path()).unwrap(),
                match policy {
                    "direct" => Some(ubaa_core::facade::ConnectionMode::Direct),
                    "webvpn" => Some(ubaa_core::facade::ConnectionMode::WebVpn),
                    "auto" => None,
                    _ => unreachable!(),
                },
                TestProbe::Never,
            )
            .unwrap(),
        );
        let appeal = IhomeCreateAppealRequest {
            category_id: 1,
            content: "维修".into(),
            public_visible: true,
            anonymous: false,
        };
        let evaluation = IhomeSubmitEvaluationRequest {
            appeal_id: 42,
            department_code: "A".into(),
            speed: 5,
            satisfaction: 4,
            degree: 3,
            content: String::new(),
        };
        for error in [
            client
                .ihome_set_reaction(42, IhomeReaction::Follow, true, expected)
                .await
                .unwrap_err(),
            client
                .ihome_create_appeal(appeal, expected)
                .await
                .unwrap_err(),
            client
                .ihome_submit_evaluation(evaluation, expected)
                .await
                .unwrap_err(),
        ] {
            assert_eq!(error.code, BridgeErrorCode::InvalidInput);
            assert_eq!(error.resolved_route, Some(actual));
            assert!(!error.retryable);
        }
        assert_eq!(
            transport.requests().unwrap(),
            [] as [ubaa_core::facade::testing::HttpRequest; 0]
        );
        client.dispose().await.unwrap();
    }
}

#[tokio::test]
async fn ihome_同意用户须知经bridge提交一次并返回路线元数据() {
    use ubaa_core::facade::testing::{
        ExpectedRequest, HttpMethod, HttpResponse, RouteSessionSnapshot, RouteSessions,
    };

    let root = test_temp_dir("ihome_agree").unwrap();
    let sso_url =
        "https://sso.buaa.edu.cn/login?service=http%3A%2F%2Fi.buaa.edu.cn%2Fapi%2FauthLogin";
    let callback_url = "https://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket";
    let agree_url = "https://i.buaa.edu.cn/api/user_agree";

    let mut sso_resp = HttpResponse::new(302, sso_url, vec![]);
    sso_resp.headers.insert(
        "Location".into(),
        vec!["http://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket".into()],
    );
    let mut cb_resp = HttpResponse::new(302, callback_url, vec![]);
    cb_resp.headers.insert(
        "Location".into(),
        vec!["https://i.buaa.edu.cn/web/#/login?type=0&token=fixture-token".into()],
    );
    let agree_resp = HttpResponse::new(
        200,
        agree_url,
        br#"{"code":20000,"success":true,"message":"success"}"#.to_vec(),
    );

    let transport = MockTransport::new([
        ExpectedRequest::new(HttpMethod::Get, sso_url, sso_resp),
        ExpectedRequest::new(HttpMethod::Get, callback_url, cb_resp),
        ExpectedRequest::new(HttpMethod::Post, agree_url, agree_resp),
    ]);
    let store = EncryptedFileSessionStore::fixture(root.path()).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let client = BridgeClient::from_core(
        UbaaClient::with_routing(
            transport.clone(),
            MockTransport::new([]),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap(),
    );
    let meta = client.ihome_accept_agreement().await.unwrap();
    assert_eq!(meta.route, crate::api::mirrors::ConnectionMode::Direct);
    let requests = transport.requests().unwrap();
    assert_eq!(requests.len(), 3);
    assert_eq!(requests[2].method, HttpMethod::Post);
    assert_eq!(requests[2].body, [] as [u8; 0]);
    assert_eq!(
        requests[2].headers.get("Authorization").map(String::as_str),
        Some("Bearer fixture-token")
    );
    client.dispose().await.unwrap();
}
