//! 并行只读恢复的路线单飞隔离必须保留另一条路线的会话与业务凭据。
use super::*;

#[test]
fn 并发401单飞清理只作用于目标路线且不误伤另一条路线() {
    let fixture = Fixture::new(0, true, None);
    crate::facade::testing::set_test_route_config(
        &fixture.client,
        RouteConfig::parse(
            "[route]\ndefault = \"webvpn\"\n[route.features]\nschedule = \"direct\"\n",
        )
        .unwrap(),
    );
    let first = fixture.client.fork_parallel_readonly().unwrap();
    let second = fixture.client.fork_parallel_readonly().unwrap();
    let direct = fixture
        .client
        .state_for(ConnectionMode::Direct)
        .feature_state
        .clone();
    let webvpn = fixture
        .client
        .state_for(ConnectionMode::WebVpn)
        .feature_state
        .clone();
    let initial = direct.lifecycle_generation();
    let webvpn_generation = webvpn.lifecycle_generation();
    webvpn.cgyy.set("synthetic-webvpn-token".into());

    fixture
        .transport
        .response_status
        .store(401, Ordering::SeqCst);
    let rt = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let (first_res, second_res) = rt.block_on(async {
        tokio::join!(
            first.recover_required_session(ReadonlyFeature::Schedule),
            second.recover_required_session(ReadonlyFeature::Schedule),
        )
    });
    for res in [&first_res, &second_res] {
        let err = res.as_ref().unwrap_err();
        assert_eq!(err.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(err.resolution.unwrap().mode, ConnectionMode::Direct);
    }

    let current = fixture.client.fork_parallel_readonly().unwrap();
    let current_webvpn_identity = current
        .state_for(ConnectionMode::WebVpn)
        .authentication_generation();
    assert!(
        current
            .runtime_for(ConnectionMode::WebVpn)
            .ensure_session_revision()
            .is_ok()
    );
    fixture
        .transport
        .response_status
        .store(200, Ordering::SeqCst);
    let result = rt.block_on(current.recover_required_session(ReadonlyFeature::Network));

    let actual = (
        result.as_ref().map(|r| r.resolution.mode).ok(),
        direct.lifecycle_generation() == initial,
        webvpn.lifecycle_generation(),
        fixture
            .client
            .state_for(ConnectionMode::WebVpn)
            .authentication_revoked(),
        current
            .state_for(ConnectionMode::WebVpn)
            .authentication_generation()
            == current_webvpn_identity,
        current
            .runtime_for(ConnectionMode::WebVpn)
            .ensure_session_revision()
            .is_ok(),
        webvpn.cgyy.token(),
    );
    assert_eq!(
        actual,
        (
            Some(ConnectionMode::WebVpn),
            true,
            webvpn_generation,
            false,
            true,
            true,
            Some("synthetic-webvpn-token".into()),
        ),
        "新组 WebVPN 读取必须成功，且 Direct 401 单飞不得撤销 WebVPN：{result:?}",
    );
}
