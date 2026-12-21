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
    assert_eq!(unknown.code, BridgeErrorCode::OutcomeUnknown);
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
        Some(ubaa_core::facade::ConnectionMode::Direct),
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
        Some(ubaa_core::facade::ConnectionMode::Direct),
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

#[tokio::test]
async fn 任务路线改变时两类提交都在发送前拒绝() {
    use super::super::BridgeLibraryLoanRenewRequest;
    use BridgeConnectionMode::{Direct, WebVpn};
    let root = test_root("task-route");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let transport = MockTransport::new([]);
    install_core(
        &client,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        transport.clone(),
        transport.clone(),
    );
    let loan = BridgeLibraryLoanRenewRequest {
        loan_id: "loan-local".into(),
        due_date: None,
        renew_times: Some(0),
        can_renew_times: Some(1),
    };
    let booking = BridgeCgyySubmitReservationRequest {
        venue_site_id: 4,
        reservation_date: "2026-12-24".into(),
        selections: vec![BridgeCgyyReservationSelection {
            space_id: 6,
            time_id: 101,
            venue_space_group_id: None,
        }],
        phone: "010-00000000".into(),
        theme: "预约测试".into(),
        purpose_type: 1,
        joiner_num: 1,
        activity_content: "讨论".into(),
        joiners: "合成参与者".into(),
        is_philosophy_social_sciences: false,
        is_off_school_joiner: false,
    };
    for error in [
        client
            .library_loan_renew_if_route_matches(loan, WebVpn)
            .await
            .unwrap_err(),
        client
            .cgyy_submit_reservation_if_route_matches(booking, WebVpn)
            .await
            .unwrap_err(),
    ] {
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);
        assert_eq!(error.resolved_route, Some(Direct));
        assert!(!error.retryable);
    }
    let error = client.library_loans_on_route(WebVpn).await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::PermissionDenied);
    assert_eq!(transport.requests().unwrap(), [] as [HttpRequest; 0]);
    client.dispose().await.unwrap();
    let _ = std::fs::remove_dir_all(root);
}
