use super::*;
use crate::api::client::BridgeErrorCode;
use crate::api::mirrors::ConnectionMode;
use ubaa_core::facade::testing::HttpRequest;

const QR_CONTENT: &str =
    "app/course/stu_scan_sign.action?courseSchedId=class-fixture&timestamp=1796083200000";
const QR_PNG: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../fixtures/signin/scan-qr.png"
));

#[tokio::test]
async fn 本地解码与解析投影签到目标并返回稳定输入错误() {
    let decoded = BridgeClient::decode_qr_image(QR_PNG.to_vec())
        .await
        .unwrap();
    assert_eq!(decoded, QR_CONTENT);
    let qr = BridgeClient::parse_signin_scan_qr(decoded).unwrap();
    assert_eq!(qr.course_id, "class-fixture");
    assert_eq!(qr.timestamp, "1796083200000");

    let image_error = BridgeClient::decode_qr_image(vec![0; 16])
        .await
        .unwrap_err();
    assert_eq!(image_error.code, BridgeErrorCode::InvalidInput);
    let qr_error = BridgeClient::parse_signin_scan_qr("无效签到码".into()).unwrap_err();
    assert_eq!(qr_error.code, BridgeErrorCode::InvalidInput);
}

#[tokio::test]
async fn 扫码签到保留所需路线认证错误与销毁状态() {
    let root = test_root("signin-scan");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let direct = MockTransport::new([]);
    let webvpn = MockTransport::new([]);
    install_core(
        &client,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        direct.clone(),
        webvpn.clone(),
    );

    let error = client.prepare_signin_scan().await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::AuthenticationRequired);
    assert_eq!(error.resolved_route, Some(ConnectionMode::Direct));

    client.dispose().await.unwrap();
    let error = client.prepare_signin_scan().await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::ClientDisposed);
    assert_eq!(direct.requests().unwrap(), [] as [HttpRequest; 0]);
    assert_eq!(webvpn.requests().unwrap(), [] as [HttpRequest; 0]);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 扫码准备和提交在并发无锁读取下可立即推进() {
    let root = test_root("signin-scan-concurrent");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        MockTransport::new([]),
        MockTransport::new([]),
    );
    let cancelled = super::super::signin::BridgeSigninScanPreparation::cancelled_for_test();
    let mut prepare = std::pin::pin!(client.prepare_signin_scan());
    let std::task::Poll::Ready(result) = futures_util::poll!(&mut prepare) else {
        panic!("扫码准备不应阻塞");
    };
    assert_eq!(
        result.unwrap_err().code,
        BridgeErrorCode::AuthenticationRequired
    );
    let mut commit = std::pin::pin!(client.commit_signin_scan(&cancelled, QR_CONTENT.into()));
    let std::task::Poll::Ready(result) = futures_util::poll!(&mut commit) else {
        panic!("扫码提交不应阻塞");
    };
    assert_eq!(result.unwrap_err().code, BridgeErrorCode::InvalidInput);
    let mut reauth = std::pin::pin!(
        client.reauthenticate_ibuaa("fixture-user".into(), "synthetic-password".into())
    );
    let std::task::Poll::Ready(result) = futures_util::poll!(&mut reauth) else {
        panic!("原生重认证不应阻塞");
    };
    assert_eq!(
        result.unwrap_err().code,
        BridgeErrorCode::AuthenticationRequired
    );
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 扫码准备透传原生会话不可用诊断() {
    let root = test_root("signin-scan-native-diag");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        MockTransport::new([]),
        MockTransport::new([]),
    );

    let error = client.prepare_signin_scan().await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::AuthenticationRequired);
    let diagnostic = ubaa_core::facade::ErrorDiagnostic::from_json(
        error.diagnostic_json.as_deref().expect("应包含诊断"),
    )
    .expect("诊断格式有效");
    assert_eq!(diagnostic.stage.as_deref(), Some("ibuaa_native"));
    assert_eq!(
        diagnostic.reason.as_deref(),
        Some("native_session_unavailable")
    );
    client.dispose().await.unwrap();
    let _ = std::fs::remove_dir_all(root);
}
