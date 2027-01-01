use super::{BridgeClient, BridgeErrorCode};
use std::sync::Arc;
use ubaa_core::facade as core;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, ExpectedRequest, HttpMethod, HttpResponse, MockTransport,
    PanicTransport, TestProbe, to_webvpn_url,
};

fn account_store(root: &std::path::Path) -> EncryptedFileSessionStore {
    use ubaa_core::{
        account::{AccountId, AccountPaths},
        crypto::AccountKey,
    };
    let paths = AccountPaths::new(
        root.join("core"),
        AccountId::parse("0123456789abcdef0123456789abcdef").unwrap(),
    );
    EncryptedFileSessionStore::new(&paths, &AccountKey::from_bytes([7; 32])).unwrap()
}

fn seed_session(store: &EncryptedFileSessionStore) {
    let route = |domain: &str, value: &str| {
        let mut cookie = core::testing::StoredCookie::fixture("SESSION", value);
        cookie.domain = domain.into();
        core::testing::RouteSessionSnapshot {
            cookies: vec![cookie],
            authenticated_at: 1,
            last_activity: 1,
        }
    };
    store
        .save_routes(&core::testing::RouteSessions::new(
            Some(route("sso.buaa.edu.cn", "direct")),
            Some(route("d.buaa.edu.cn", "vpn")),
        ))
        .unwrap();
}

async fn pause_cleanup(worker: Arc<BridgeClient>, entered: Arc<tokio::sync::Notify>) {
    let client = worker.current_client().unwrap();
    let _cleanup = worker.begin_logout(&client).await.unwrap();
    entered.notify_one();
    std::future::pending::<()>().await;
}

fn fixture() -> std::path::PathBuf {
    let root = std::env::temp_dir().join(format!("ubaa-scoped-logout-{}", uuid::Uuid::new_v4()));
    std::fs::create_dir_all(&root).unwrap();
    root
}
#[tokio::test]
async fn 票据绑定校验密钥参数() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_ibuaa_ticket").unwrap();
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();

    client
        .bind_ibuaa_ticket_key(Some("fixture-user".into()), Some(vec![8; 32]))
        .await
        .unwrap();
    for (account, key) in [
        (Some("fixture-user".into()), Some(vec![8; 31])),
        (Some("fixture-user".into()), Some(vec![8; 33])),
        (Some("fixture-user".into()), None),
        (None, Some(vec![8; 32])),
        (Some(" ".into()), Some(vec![8; 32])),
    ] {
        let error = client
            .bind_ibuaa_ticket_key(account, key)
            .await
            .unwrap_err();
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    }
    client.bind_ibuaa_ticket_key(None, None).await.unwrap();
}

#[tokio::test]
async fn 已销毁客户端拒绝绑定和清理票据() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_closed_ibuaa_ticket").unwrap();
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    client.dispose().await.unwrap();

    for error in [
        client
            .bind_ibuaa_ticket_key(Some("fixture-user".into()), Some(vec![8; 32]))
            .await
            .unwrap_err(),
        client
            .reauthenticate_ibuaa("fixture-user".into(), "synthetic-password".into())
            .await
            .unwrap_err(),
    ] {
        assert_eq!(error.code, BridgeErrorCode::ClientDisposed);
    }
}

#[tokio::test]
async fn 不保留会话激活账号会删除残留会话文件() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_no_retain_deletes").unwrap();
    let id = ubaa_core::account::AccountId::parse("0123456789abcdef0123456789abcdef").unwrap();
    let paths = ubaa_core::account::AccountPaths::new(&root, id.clone());
    let store =
        EncryptedFileSessionStore::new(&paths, &ubaa_core::crypto::AccountKey::from_bytes([7; 32]))
            .unwrap();
    seed_session(&store);
    assert!(paths.session_file().is_file());

    let bridge = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    bridge
        .bind_account_generation(1, false, Some("synthetic-user".into()))
        .unwrap();
    bridge
        .activate_account(id.to_string(), "synthetic-user".into(), vec![7; 32])
        .await
        .unwrap();
    assert!(!paths.session_file().exists());
    bridge.dispose().await.unwrap();
}

#[tokio::test]
async fn 原生重认证拒绝空用户名或空密码() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_reauth_input").unwrap();
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    for (username, password) in [("", "pw"), (" ", "pw"), ("user", "")] {
        let error = client
            .reauthenticate_ibuaa(username.into(), password.into())
            .await
            .unwrap_err();
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    }
    client.dispose().await.unwrap();
}

#[tokio::test]
async fn 旧代次撤销和非法绑定不影响新绑定中的交互登录() {
    let root = fixture();
    let client = BridgeClient::open(root.join("core").to_string_lossy().into()).unwrap();
    client.bind_account_generation(1, false, None).unwrap();
    let stale = client.account_fence();
    client
        .bind_account_generation(2, true, Some("fixture-user".into()))
        .unwrap();
    assert!(stale.check().is_err());
    let login = client
        .begin_interactive_login("fixture-user".into())
        .unwrap();
    assert!(login.inner.is_active());

    for generation in [0, -1] {
        let error = client
            .bind_account_generation(generation, true, None)
            .unwrap_err();
        assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    }
    stale.revoke();
    assert!(login.inner.is_active());
    client
        .current_client()
        .unwrap()
        .account_fence()
        .unwrap()
        .check()
        .unwrap();
    client.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}
#[tokio::test]
async fn 切换账号不把旧缓存交给新代次() {
    let root = ubaa_test_support::test_temp_dir("bridge_switch_cache").unwrap();
    let bridge = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    bridge
        .bind_account_generation(1, true, Some("first".into()))
        .unwrap();
    bridge
        .activate_account("a".repeat(32), "first".into(), vec![7; 32])
        .await
        .unwrap();
    let original = bridge.local_cache().unwrap().unwrap();
    bridge
        .bind_account_generation(2, true, Some("first".into()))
        .unwrap();
    assert!(original.usage().is_err());
    assert!(bridge.local_cache().unwrap().unwrap().usage().is_ok());
    bridge
        .bind_account_generation(3, true, Some("second".into()))
        .unwrap();
    assert!(bridge.local_cache().unwrap().is_none());
    assert!(bridge.expected_identity().is_none());
    assert!(bridge.cache_usage().await.is_err());
    bridge.dispose().await.unwrap();
}

#[tokio::test]
async fn 退出期间绑定下一代次立即撤销清理许可() {
    let root = ubaa_test_support::test_temp_dir("bridge_logout_rebind").unwrap();
    let entered = Arc::new(tokio::sync::Notify::new());
    let bridge = Arc::new(BridgeClient::from_core(
        core::UbaaClient::with_routing(
            PanicTransport,
            PanicTransport,
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    ));
    bridge
        .bind_account_generation(1, true, Some("first".into()))
        .unwrap();
    let worker = bridge.clone();
    let task = tokio::spawn(pause_cleanup(worker, entered.clone()));
    entered.notified().await;
    let client = bridge.current_client().unwrap();
    let cleanup = client.account_fence().unwrap();
    bridge
        .bind_account_generation(2, true, Some("second".into()))
        .unwrap();
    assert!(cleanup.check().is_err());
    task.abort();
    assert!(task.await.unwrap_err().is_cancelled());
    let active = client.account_fence().unwrap();
    active.check().unwrap();
    assert!(active.same_scope(&bridge.account_fence()));
    bridge.dispose().await.unwrap();
}

#[tokio::test]
async fn 条件退出只在指定操作使用撤销票据并恢复旧归属() {
    let root = fixture();
    let url = "https://sso.buaa.edu.cn/logout";
    let routed = to_webvpn_url(url).unwrap();
    let direct = MockTransport::new([ExpectedRequest::new(
        HttpMethod::Get,
        url,
        HttpResponse::new(200, url, Vec::new()),
    )]);
    let web = MockTransport::new([ExpectedRequest::new(
        HttpMethod::Get,
        &routed,
        HttpResponse::new(200, &routed, Vec::new()),
    )]);
    let bridge = BridgeClient::open(root.join("core").to_string_lossy().into()).unwrap();
    seed_session(&account_store(&root));
    bridge.replace_core_for_test(
        core::UbaaClient::with_routing(
            direct.clone(),
            web.clone(),
            account_store(&root),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge.bind_account_generation(1, true, None).unwrap();
    bridge
        .activate_account(
            "0123456789abcdef0123456789abcdef".into(),
            "synthetic-user".into(),
            vec![7; 32],
        )
        .await
        .unwrap();
    assert_eq!(bridge.cache_usage().await.unwrap().entry_count, 0);
    bridge.revoke_account_generation();
    bridge.logout().await.unwrap();
    let mut cache = core::OfflineRepository::open(
        &root.join("core"),
        "0123456789abcdef0123456789abcdef",
        core::CacheKey::new([7; 32]),
        core::CacheLimits::default(),
    )
    .unwrap();
    assert!(matches!(
        cache.begin_fence(),
        Err(core::CacheError::Inactive)
    ));
    drop(cache);
    tokio::task::yield_now().await;
    for (transport, expected) in [(&direct, "SESSION=direct"), (&web, "SESSION=vpn")] {
        let sent = transport.write_requests().unwrap();
        assert_eq!(sent.len(), 1);
        assert!(
            sent[0]
                .headers
                .get("Cookie")
                .is_some_and(|cookie| cookie == expected)
        );
    }
    assert_eq!(direct.requests().unwrap().len(), 1);
    assert_eq!(web.requests().unwrap().len(), 1);
    direct.assert_exhausted().unwrap();
    web.assert_exhausted().unwrap();
    assert!(
        bridge
            .current_client()
            .unwrap()
            .account_fence()
            .unwrap()
            .check()
            .is_err()
    );
    let before = direct.requests().unwrap().len();
    assert!(
        bridge
            .bykc_chosen_courses(crate::api::read::BridgeReadMode::Auto)
            .await
            .is_err()
    );
    assert_eq!(direct.requests().unwrap().len(), before);
    assert!(bridge.cache_usage().await.is_err());
    // 受限 RPC 结束后，普通客户端仍持旧票据，不能重新打开实际缓存。
    assert!(bridge.account_fence().check().is_err());
    assert!(
        bridge
            .activate_account(
                "0123456789abcdef0123456789abcdef".into(),
                "synthetic-user".into(),
                vec![7; 32],
            )
            .await
            .is_err()
    );
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}
#[tokio::test]
async fn 退出_future取消也恢复旧归属不遗留活动清理许可() {
    let root = fixture();
    let entered = Arc::new(tokio::sync::Notify::new());
    let bridge = Arc::new(BridgeClient::open(root.join("core").to_string_lossy().into()).unwrap());
    bridge.replace_core_for_test(
        core::UbaaClient::with_routing(
            PanicTransport,
            MockTransport::new([]),
            account_store(&root),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge.bind_account_generation(1, true, None).unwrap();
    bridge
        .activate_account(
            "0123456789abcdef0123456789abcdef".into(),
            "synthetic-user".into(),
            vec![7; 32],
        )
        .await
        .unwrap();
    assert_eq!(bridge.cache_usage().await.unwrap().entry_count, 0);
    bridge.revoke_account_generation();
    let worker = bridge.clone();
    let task = tokio::spawn(pause_cleanup(worker, entered.clone()));
    entered.notified().await;
    task.abort();
    assert!(task.await.unwrap_err().is_cancelled());
    assert!(
        bridge
            .current_client()
            .unwrap()
            .account_fence()
            .unwrap()
            .check()
            .is_err()
    );
    assert!(bridge.cache_usage().await.is_err());
    // 受限 RPC 结束后，普通客户端仍持旧票据，不能重新打开实际缓存。
    assert!(bridge.account_fence().check().is_err());
    assert!(
        bridge
            .activate_account(
                "0123456789abcdef0123456789abcdef".into(),
                "synthetic-user".into(),
                vec![7; 32],
            )
            .await
            .is_err()
    );
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 退出传输错误或panic后恢复旧归属且旧缓存仍被拒绝() {
    for panic in [false, true] {
        let root = fixture();
        let bridge = BridgeClient::open(root.join("core").to_string_lossy().into()).unwrap();
        let session = account_store(&root);
        seed_session(&session);
        let client = if panic {
            core::UbaaClient::with_routing(
                PanicTransport,
                MockTransport::new([]),
                session,
                None,
                TestProbe::Never,
            )
        } else {
            // 空脚本在任何请求时返回错误，绝不访问真实 HTTP。
            core::UbaaClient::with_routing(
                MockTransport::new([]),
                MockTransport::new([]),
                session,
                None,
                TestProbe::Never,
            )
        }
        .unwrap();
        bridge.replace_core_for_test(client);
        bridge.bind_account_generation(1, true, None).unwrap();
        bridge
            .activate_account(
                "0123456789abcdef0123456789abcdef".into(),
                "synthetic-user".into(),
                vec![7; 32],
            )
            .await
            .unwrap();
        bridge.revoke_account_generation();
        if panic {
            let client = bridge.clone();
            crate::api::simple::panic_wire::async_panic(async move {
                let core = client.current_client().unwrap();
                let _cleanup = client.begin_logout(&core).await.unwrap();
                panic!("合成本地清理异常");
            });
        } else {
            bridge.logout().await.unwrap();
            tokio::task::yield_now().await;
        }
        assert!(bridge.account_fence().check().is_err());
        assert!(bridge.cache_usage().await.is_err());
        assert!(
            bridge
                .activate_account(
                    "0123456789abcdef0123456789abcdef".into(),
                    "synthetic-user".into(),
                    vec![7; 32],
                )
                .await
                .is_err()
        );
        bridge.dispose().await.unwrap();
        drop(bridge);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 受限退出本地失败也恢复旧归属不采纳更新版本() {
    let root = fixture();
    let bridge = BridgeClient::open(root.join("core").to_string_lossy().into()).unwrap();
    bridge.replace_core_for_test(
        core::UbaaClient::with_routing(
            PanicTransport,
            MockTransport::new([]),
            account_store(&root),
            None,
            TestProbe::Never,
        )
        .unwrap(),
    );
    bridge.bind_account_generation(1, true, None).unwrap();
    bridge.revoke_account_generation();
    let store = account_store(&root);
    seed_session(&store);
    let newer = store.routes().unwrap();
    assert!(bridge.logout().await.is_err());
    assert_eq!(store.routes().unwrap(), newer);
    assert!(
        bridge
            .current_client()
            .unwrap()
            .account_fence()
            .unwrap()
            .check()
            .is_err()
    );
    bridge.dispose().await.unwrap();
    drop(bridge);
    std::fs::remove_dir_all(root).unwrap();
}
