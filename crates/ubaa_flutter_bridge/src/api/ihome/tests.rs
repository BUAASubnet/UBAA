use super::BridgeClient;
use crate::api::client::BridgeErrorCode;
use crate::api::mirrors::IhomeReaction;
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::testing::{FileSessionStore, MockTransport, TestProbe};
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
                FileSessionStore::new(root.path()).unwrap(),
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
        let error = client
            .ihome_set_reaction(42, IhomeReaction::Follow, true, expected)
            .await
            .unwrap_err();
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);
        assert_eq!(error.resolved_route, Some(actual));
        assert!(!error.retryable);
        assert_eq!(
            transport.requests().unwrap(),
            [] as [ubaa_core::facade::testing::HttpRequest; 0]
        );
        client.dispose().await.unwrap();
    }
}
