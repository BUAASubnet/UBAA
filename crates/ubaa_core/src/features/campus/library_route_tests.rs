use super::*;

#[test]
fn 借阅列表仅将_webvpn_跳回图书馆原站识别为路线不支持() {
    let original = format!("{LIB_LIST}?page=1&pageSize=20");
    for (mode, location, code) in [
        (
            ConnectionMode::WebVpn,
            original.as_str(),
            crate::error::ErrorCode::PermissionDenied,
        ),
        (
            ConnectionMode::Direct,
            original.as_str(),
            crate::error::ErrorCode::UpstreamChanged,
        ),
        (
            ConnectionMode::WebVpn,
            "https://sso.buaa.edu.cn/login",
            crate::error::ErrorCode::UpstreamChanged,
        ),
    ] {
        let mut redirect = Step::redirect(&original, location);
        redirect.body = format!(r#"<a href="{location}">Found</a>"#);
        let (mut client, scenario, _) = runtime(mode, vec![redirect]);
        block_on_test(async {
            let error = super::super::super::current_loans(&mut client)
                .await
                .unwrap_err();
            assert_eq!(error.code, code);
        });
        assert_eq!(scenario.lock().unwrap().requests.len(), 1);
    }
}

#[cfg(feature = "test-contract")]
#[tokio::test]
async fn 借阅核对固定直连且拒绝通过其他路线读取() {
    use crate::facade::testing::{
        DualSessionSnapshot, FileSessionStore, GatewayProbe, RouteConfig, RouteSessionSnapshot,
    };
    use crate::facade::{
        ErrorCode, LibraryLoanRenewRequest, LibraryRenewStatus, NetworkState, UbaaClient,
    };

    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            panic!("固定路线核对不应探测网络");
        }
    }

    let root = crate::test_tmp::test_temp_dir("library_readback").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    let session = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1,
        last_activity: 1,
    };
    store
        .save_dual(&DualSessionSnapshot::new(
            Some(session.clone()),
            Some(session.clone()),
        ))
        .unwrap();
    let steps = [1, 2]
        .into_iter()
        .flat_map(|times| {
            [
                Step::json(
                    &format!("{LIB_LIST}?page=1&pageSize=20"),
                    loan_page(1, 1, 1, &[loan_row("loan-1", "bar-1", times, "normal")]),
                ),
                Step::json(
                    &format!("{LIB_MAX}?page=1&pageSize=20"),
                    max_page(&[("bar-1", 2)]),
                ),
            ]
        })
        .collect();
    let (_, direct, _) = runtime(ConnectionMode::Direct, steps);
    let (_, vpn, _) = runtime(ConnectionMode::WebVpn, vec![]);
    let client = UbaaClient::with_routing(
        Transport(direct.clone()),
        Transport(vpn.clone()),
        store.clone(),
        // 默认路线与提交时不同，回查仍只能用调用方指定的直连。
        RouteConfig::parse("[route]\ndefault = \"webvpn\"\n").unwrap(),
        NoProbe,
    )
    .unwrap();
    let error = client
        .library_loans_on_route(ConnectionMode::WebVpn)
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::PermissionDenied);
    assert_eq!(direct.lock().unwrap().requests.len(), 0);
    let before = client
        .library_loans_on_route(ConnectionMode::Direct)
        .await
        .unwrap();
    let baseline = LibraryLoanRenewRequest::from(&before.data.entries[0]);
    let after = client
        .library_loans_on_route(before.pinned_route)
        .await
        .unwrap();
    assert_eq!(after.pinned_route, ConnectionMode::Direct);
    assert_eq!(after.data.entries[0].can_renew_times, Some(0));
    assert_eq!(
        baseline.verify_readback(&after.data),
        LibraryRenewStatus::Applied {
            due_date: after.data.entries[0].due_day()
        }
    );
    store
        .save_dual(&DualSessionSnapshot::new(None, Some(session)))
        .unwrap();
    assert!(
        client
            .library_loans_on_route(ConnectionMode::Direct)
            .await
            .is_err()
    );
    assert_eq!(direct.lock().unwrap().requests.len(), 4);
    assert_eq!(vpn.lock().unwrap().requests.len(), 0);
}

#[test]
fn 续借提交前任一基线变化均不发送() {
    use crate::facade::{ErrorCode, LibraryLoanRenewRequest};
    block_on_test(async {
        for (date, times, left) in [
            ("2026-11-30 23:59:00", 1, 2),
            ("2026-12-01 23:59:00", 0, 2),
            ("2026-12-01 23:59:00", 1, 1),
        ] {
            let (mut client, trace, _) = renewal_runtime(
                loan_page(1, 1, 1, &[loan_row("loan-1", "bar-1", 1, "normal")]),
                max_page(&[("bar-1", 3)]),
                Step::post(LIB_RENEW, "", ""),
            );
            let request = LibraryLoanRenewRequest {
                loan_id: "loan-1".into(),
                due_date: Some(date.into()),
                renew_times: Some(times),
                can_renew_times: Some(left),
            };
            let error = crate::features::campus::renew(&mut client, request)
                .await
                .unwrap_err();
            assert_eq!(error.code, ErrorCode::InvalidInput);
            assert_eq!(trace.lock().unwrap().requests.len(), 2);
        }
    });
}
