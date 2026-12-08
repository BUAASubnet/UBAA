use super::*;

#[tokio::test]
async fn 恢复的业务路线必须先核验自身账号且同代次复用核验() {
    let root = test_root("route_owner");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    drop(client);
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    client.remember_account_username(ACCOUNT);
    state.identity_checks.store(0, Ordering::SeqCst);
    client.get_user_info().await.unwrap();
    client.get_user_info().await.unwrap();
    assert_eq!(state.identity_checks.load(Ordering::SeqCst), 1);

    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let before = state.uc_userinfo_calls.load(Ordering::SeqCst);
    let failed = client.get_user_info().await.unwrap_err();
    assert_eq!(failed.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(failed.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(state.uc_userinfo_calls.load(Ordering::SeqCst), before);
    state.direct_zero_byte_fail.store(false, Ordering::SeqCst);
    assert_eq!(
        client
            .get_user_info()
            .await
            .unwrap()
            .data
            .school_id
            .as_deref(),
        Some(ACCOUNT)
    );
}

#[tokio::test]
async fn 双路线显式登录只保留与所请求账号一致的成功路线() {
    use ubaa_core::facade::{DualLoginInput, LoginReadiness};
    let root = test_root("login_owner");
    let state = V2MockState::default();
    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    let (client, _, store) = make_client(&root, state, NetworkState::Campus);
    let outcome = client
        .login(DualLoginInput {
            username: ACCOUNT.into(),
            password: SecretValue::new("fixture-password"),
        })
        .await
        .unwrap();
    assert_eq!(outcome.readiness, LoginReadiness::Partial);
    assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);
    assert!(
        store
            .load_dual()
            .unwrap()
            .unwrap()
            .sessions
            .webvpn
            .is_none()
    );
    assert!(client.get_user_info().await.is_ok());
}

#[tokio::test]
async fn 同号重新登录后丢弃旧会话迟到的资料() {
    let root = test_root("late_profile");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    *state.block_direct_notify.lock().unwrap() = Some((entered.clone(), release.clone()));
    let client = Arc::new(client);
    let reader = client.clone();
    let pending = tokio::spawn(async move { reader.get_user_info().await });
    entered.notified().await;
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    release.notify_one();
    assert!(pending.await.unwrap().is_err());
    assert!(
        client
            .read_cached_query(CacheQuery::DisplayProfile)
            .unwrap()
            .is_none()
    );
    assert!(client.get_user_info().await.is_ok());
}

#[tokio::test]
async fn 非幂等写在初选和回退的异号路线都拒绝发出() {
    use ubaa_core::facade::testing::{RouteConfig, set_test_route_config};
    for pinned in [true, false] {
        let root = test_root("write_owner");
        let state = V2MockState::default();
        let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            client
                .login_required_route(route, login_input())
                .await
                .unwrap();
        }
        drop(client);
        let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
        let _cache = open_bound_cache(&root, &client);
        state.webvpn_other_identity.store(true, Ordering::SeqCst);
        if pinned {
            set_test_route_config(
                &client,
                RouteConfig::parse("[route]\ndefault = \"webvpn\"\n").unwrap(),
            );
        } else {
            state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
        }
        let error = client
            .cgyy_cancel_order(CgyyCancelOrderRequest { order_id: 77 })
            .await
            .unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
        assert_eq!(state.cgyy_cancellations.load(Ordering::SeqCst), 0);
    }
}
