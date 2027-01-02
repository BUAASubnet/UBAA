use super::*;
use crate::api::mirrors::ConnectionMode;
use ubaa_core::facade::{AccountKey, CacheLimits, OfflineRepository};

#[tokio::test]
async fn 直接领域写入通过单阶段执行并推进sqlite写版本号() {
    let root = test_root("direct-bykc-select-mutation-seq");
    std::fs::create_dir_all(&root).unwrap();
    let account_id = "0123456789abcdef0123456789abcdef";
    let raw_key = [0x33u8; 32];
    let mut repo = OfflineRepository::open(
        &root,
        account_id,
        &AccountKey::from_bytes(raw_key),
        CacheLimits::default(),
    )
    .unwrap();
    let seq_before = repo.mutation_seq().unwrap();

    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        bykc_login_request(),
        eligible_bykc_detail_request(),
        ExpectedRequest::new(
            HttpMethod::Post,
            "https://bykc.buaa.edu.cn/sscv/choseCourse",
            HttpResponse::new(
                200,
                "https://bykc.buaa.edu.cn/sscv/choseCourse",
                r#"{"status":"0","data":{"id":42,"courseNewStatus":1},"message":"选课成功"}"#
                    .as_bytes()
                    .to_vec(),
            ),
        ),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let core = UbaaClient::with_routing(
        direct.clone(),
        MockTransport::new([]),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    core.bind_sqlite_repository(repo);
    client.replace_core_for_test(core);

    let result = client
        .bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .unwrap();
    assert!(result.success);
    assert_eq!(result.resolved_route, Some(ConnectionMode::Direct));
    assert_eq!(result.message, "选课成功");
    let seq_after = client
        .current_client()
        .unwrap()
        .check_mutation_seq()
        .unwrap();
    assert!(seq_after > seq_before);
    direct.assert_exhausted().unwrap();

    client.dispose().await.unwrap();
    // Verify external SQLite observer sees the bumped mutation_seq too.
    repo = OfflineRepository::open(
        &root,
        account_id,
        &AccountKey::from_bytes(raw_key),
        CacheLimits::default(),
    )
    .unwrap();
    assert_eq!(repo.mutation_seq().unwrap(), seq_after);
    drop(repo);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 直接博雅签到仅命中已解析路线并透传结果() {
    let root = test_root("direct-bykc-sign");
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        bykc_login_request(),
        bykc_all_config_request(),
        signable_bykc_chosen_request(),
        bykc_sign_write_request(200, r#"{"status":"0","message":"签到成功"}"#),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        direct.clone(),
        MockTransport::new([]),
    );

    let result = client
        .bykc_sign_course(BykcSignRequest {
            course_id: 42,
            lat: Some(39.9),
            lng: Some(116.3),
            sign_type: 1,
        })
        .await
        .unwrap();
    assert!(result.success);
    assert_eq!(result.resolved_route, Some(ConnectionMode::Direct));
    assert_eq!(result.message, "上课成功");
    direct.assert_exhausted().unwrap();
    client.dispose().await.unwrap();
    let _ = std::fs::remove_dir_all(root);
}
