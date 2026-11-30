use super::*;

#[tokio::test]
async fn 准备后路线变化在无新增请求下消费意图() {
    let root = test_root("route-change");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, true);
    let direct =
        MockTransport::with_sso_checks([bykc_login_request(), eligible_bykc_detail_request()]);
    let webvpn = MockTransport::with_sso_checks([]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store.clone(),
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .expect("准备 Direct 写入");
    assert_eq!(intent.resolved_route, BridgeConnectionMode::Direct);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);

    install_core(
        &client,
        store,
        "[route]\ndefault = \"webvpn\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let conflict = client
        .commit_write(intent.intent_id.clone())
        .await
        .expect_err("路线变化必须拒绝旧 intent");
    assert_eq!(conflict.code, BridgeErrorCode::OperationConflict);
    assert!(conflict.retryable);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);

    let reused = client
        .commit_write(intent.intent_id)
        .await
        .expect_err("冲突后的 intent 已消费");
    assert_eq!(reused.code, BridgeErrorCode::IntentExpired);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 准备后会话修订过期在无新增请求下归约为操作冲突() {
    let root = test_root("stale-session");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct =
        MockTransport::with_sso_checks([bykc_login_request(), eligible_bykc_detail_request()]);
    let webvpn = MockTransport::with_sso_checks([]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store.clone(),
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .expect("准备写入");
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);

    store
        .save_dual(&DualSessionSnapshot::new(Some(ready_slot(2_002)), None))
        .expect("推进外部会话修订");
    let conflict = client
        .commit_write(intent.intent_id.clone())
        .await
        .expect_err("过期会话必须拒绝旧 intent");
    assert_eq!(conflict.code, BridgeErrorCode::OperationConflict);
    assert!(conflict.retryable);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);

    let reused = client
        .commit_write(intent.intent_id)
        .await
        .expect_err("冲突后的 intent 已消费");
    assert_eq!(reused.code, BridgeErrorCode::IntentExpired);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 认证状态刷新会话后立即失效已准备意图() {
    let root = test_root("auth-status-invalidates-intent");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let status_url = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let direct = MockTransport::with_sso_checks([
        bykc_login_request(),
        eligible_bykc_detail_request(),
        ExpectedRequest::new(
            HttpMethod::Get,
            status_url,
            ubaa_core::facade::testing::sso_fixture_response(
                200,
                status_url,
                br#"{"code":0,"data":{"name":"Fixture User","schoolid":"TEST-0001","username":"fixture-user"}}"#
                    .to_vec(),
            ),
        ),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::with_sso_checks([]),
    )
    .await;
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .expect("准备写入");

    client.auth_status().await.expect("刷新认证状态");

    let error = client
        .commit_write(intent.intent_id)
        .await
        .expect_err("认证状态刷新后不得提交旧意图");
    assert_eq!(error.code, BridgeErrorCode::IntentExpired);
    direct.assert_exhausted().expect("不得为旧意图发送额外请求");
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 重新登录在提交等待_core_锁时仍能失效旧意图() {
    let root = test_root("intent-lock-order");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct =
        MockTransport::with_sso_checks([bykc_login_request(), eligible_bykc_detail_request()]);
    let webvpn = MockTransport::with_sso_checks([]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .expect("准备写入");

    let inner_guard = client.inner.lock().await;
    let releasing = client.release_shared_account_for_login();
    tokio::pin!(releasing);
    assert!(futures_util::poll!(releasing.as_mut()).is_pending());
    let commit = client.commit_write(intent.intent_id);
    tokio::pin!(commit);
    assert!(futures_util::poll!(commit.as_mut()).is_pending());
    drop(inner_guard);

    let (released, committed) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(releasing, commit)
    })
    .await
    .expect("换号与提交均须结束");
    released.expect("解除旧账号绑定");
    let error = committed.expect_err("被并发失效的旧意图不得继续提交");
    assert_eq!(error.code, BridgeErrorCode::IntentExpired);
    assert_eq!(direct.requests().expect("读取 Direct 请求").len(), 2);
    assert_eq!(webvpn.requests().expect("读取 WebVPN 请求").len(), 0);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 重建关闭旧后端时已在排队的意图不得发送() {
    let root = test_root("intent-close-while-queued");
    let store = seed_sessions(&root, true, false);
    let direct =
        MockTransport::with_sso_checks([bykc_login_request(), eligible_bykc_detail_request()]);
    let webvpn = MockTransport::with_sso_checks([]);
    let mut client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let close_control = client.inner.lock().await.as_ref().unwrap().close_control();
    client.close_control = close_control;
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .unwrap();

    let inner_guard = client.inner.lock().await;
    let commit = client.commit_write(intent.intent_id.clone());
    tokio::pin!(commit);
    assert!(futures_util::poll!(commit.as_mut()).is_pending());
    let closing = client.dispose();
    tokio::pin!(closing);
    assert!(futures_util::poll!(closing.as_mut()).is_pending());
    drop(inner_guard);

    let (committed, closed) = tokio::time::timeout(Duration::from_secs(5), async {
        tokio::join!(commit, closing)
    })
    .await
    .expect("关闭与提交均须结束");
    closed.unwrap();
    assert_eq!(committed.unwrap_err().code, BridgeErrorCode::ClientDisposed);
    assert_eq!(
        client
            .commit_write(intent.intent_id)
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::IntentExpired,
    );
    assert_eq!(direct.requests().unwrap().len(), 2);
    assert_eq!(webvpn.requests().unwrap().len(), 0);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn unknown_or_reused_intent_is_rejected_before_network() {
    let path = std::env::temp_dir().join(format!("ubaa-bridge-write-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&path);
    let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
    let error = client
        .commit_write("missing-intent".to_owned())
        .await
        .expect_err("missing intent");
    assert_eq!(error.code, BridgeErrorCode::IntentExpired);
    let _ = std::fs::remove_dir_all(path);
}

#[tokio::test]
async fn expired_intent_is_consumed_and_cannot_be_retried() {
    let path = std::env::temp_dir().join(format!(
        "ubaa-bridge-expired-intent-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&path);
    let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
    client.write_intents.lock().await.insert(
        "expired".to_owned(),
        PendingEntry {
            request: PendingWrite::BykcSelect(BridgeBykcCourseRequest { course_id: 1 }),
            expires_at: 0,
            resolved_route: BridgeConnectionMode::Direct,
            resolution: command_direct_resolution(),
            conflict_key: "bykc-select:1".to_owned(),
        },
    );
    let first = client
        .commit_write("expired".to_owned())
        .await
        .expect_err("expired intent");
    assert_eq!(first.code, BridgeErrorCode::IntentExpired);
    let second = client
        .commit_write("expired".to_owned())
        .await
        .expect_err("consumed intent cannot be retried");
    assert_eq!(second.code, BridgeErrorCode::IntentExpired);
    client.dispose().await.expect("dispose client");
    let _ = std::fs::remove_dir_all(path);
}

#[tokio::test]
async fn 外部共享代次撤销后旧意图不发送且原路线回读不恢复() {
    let root = test_root("shared-generation");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let materials = root.join("synthetic-materials");
    std::fs::create_dir_all(&materials).unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(materials.join(name), value).unwrap();
    }
    let direct =
        MockTransport::with_sso_checks([bykc_login_request(), eligible_bykc_detail_request()]);
    let webvpn = MockTransport::with_sso_checks([]);
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;
    let scope = crate::api::shared_account::BridgeSharedAccount::capture(
        materials.to_string_lossy().into(),
        1,
        true,
    )
    .unwrap();
    client.bind_shared_account(&scope, None).await.unwrap();
    let intent = client
        .prepare_bykc_select_course(BridgeBykcCourseRequest { course_id: 42 })
        .await
        .unwrap();
    let count = direct.requests().unwrap().len();
    let lock = std::fs::OpenOptions::new()
        .read(true)
        .write(true)
        .open(materials.join("materials.lock"))
        .unwrap();
    lock.lock().unwrap();
    std::fs::write(materials.join("account-generation.v1"), "UBAA1:2").unwrap();
    drop(lock);
    let error = client
        .commit_write(intent.intent_id.clone())
        .await
        .unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::OperationConflict);
    assert_eq!(
        client
            .commit_write(intent.intent_id)
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::IntentExpired
    );
    assert_eq!(
        client
            .bykc_chosen_courses_on_route(BridgeConnectionMode::Direct)
            .await
            .unwrap_err()
            .code,
        BridgeErrorCode::AuthenticationRequired
    );
    assert_eq!(direct.requests().unwrap().len(), count);
    assert_eq!(webvpn.requests().unwrap().len(), 0);
    client.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}
