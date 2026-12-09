use super::*;
use crate::api::client::{BridgeError, BridgeErrorCode, BridgeErrorKind};
use ubaa_core::facade::testing::HttpRequest;

#[test]
fn 普通错误即使文案相同也不能伪造会话冲突() {
    let error = UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        true,
        "local session changed in another process",
    );
    let mapped = BridgeError::from_routed(RoutedError {
        error,
        resolution: None,
    });
    assert_eq!(mapped.code, BridgeErrorCode::InternalError);
}

#[tokio::test]
async fn session_revision_conflict_maps_to_operation_conflict_at_write_boundary() {
    let mut error = session_conflict_error().await;
    error.message = "会话修订已改变，重新确认".into();
    let mapped = BridgeError::from_routed(RoutedError {
        error,
        resolution: None,
    });
    assert_eq!(mapped.code, BridgeErrorCode::OperationConflict);
}

#[tokio::test]
async fn 直接写入边界保留超时与不可用及结果未知错误分类() {
    let preflight_timeout = BridgeError::from_routed(RoutedError {
        error: UbaaError::new(
            ErrorCode::Timeout,
            ErrorKind::Network,
            true,
            "fixture preflight timeout",
        ),
        resolution: None,
    });
    assert_eq!(preflight_timeout.code, BridgeErrorCode::Timeout);

    let preflight_unavailable = BridgeError::from_routed(RoutedError {
        error: UbaaError::new(
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "fixture preflight unavailable",
        ),
        resolution: None,
    });
    assert_eq!(
        preflight_unavailable.code,
        BridgeErrorCode::UpstreamUnavailable
    );

    let unknown = BridgeError::from_routed(RoutedError {
        error: UbaaError::new(
            ErrorCode::OutcomeUnknown,
            ErrorKind::Upstream,
            false,
            "fixture write upstream unavailable",
        ),
        resolution: None,
    });
    assert_eq!(unknown.code, BridgeErrorCode::UpstreamUnavailable);
    assert_eq!(unknown.kind, BridgeErrorKind::Upstream);
    assert!(!unknown.retryable);
    assert_eq!(unknown.message, "fixture write upstream unavailable");

    let session_changed = BridgeError::from_routed(RoutedError {
        error: session_conflict_error().await,
        resolution: None,
    });
    assert_eq!(session_changed.code, BridgeErrorCode::OperationConflict);
}

// 通过真实双槽 Session 修订冲突取得原因，禁止测试用错误文案伪造内部状态。
async fn session_conflict_error() -> UbaaError {
    let root = test_root("typed-session-conflict");
    let store = seed_sessions(&root, true, true);
    let core = UbaaClient::with_routing(
        MockTransport::new([]),
        MockTransport::new([]),
        store.clone(),
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    store
        .save_dual(&DualSessionSnapshot::new(None, None))
        .unwrap();
    let error = core.bykc_courses(1, 10, false).await.unwrap_err().error;
    let _ = std::fs::remove_dir_all(root);
    error
}

#[tokio::test]
async fn 直接领域写入透传路由并在本地非法输入时零请求拒绝() {
    let root = test_root("direct-write-validation");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let direct = MockTransport::new([]);
    install_core(
        &client,
        store,
        "[route]\ndefault=\"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    );

    assert_eq!(
        client
            .bykc_select_course(BridgeBykcCourseRequest { course_id: 0 })
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(
        client
            .signin_perform(BridgeSigninPerformRequest {
                course_id: "   ".into()
            })
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(
        client
            .cgyy_cancel_order(BridgeCgyyCancelOrderRequest { order_id: 0 })
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::InvalidInput
    );
    assert_eq!(direct.requests().unwrap(), [] as [HttpRequest; 0]);
    client.dispose().await.unwrap();
    let _ = std::fs::remove_dir_all(root);
}
