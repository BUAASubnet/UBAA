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

#[tokio::test]
async fn 独立今日课表缓存拒绝异号回退() {
    use ubaa_core::facade::{OfflineCache, OfflineReadError};
    let root = test_root("today_cache_owner");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        client
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    drop(client);
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    let cache = OfflineCache::open(
        &root,
        CACHE_ACCOUNT,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let error = client.refresh_cached_today(&cache).await.unwrap_err();
    assert!(matches!(error, OfflineReadError::Read(routed)
        if routed.error.code == ErrorCode::AuthenticationRequired
        && routed.resolution.is_some_and(|route| route.mode == ConnectionMode::WebVpn)));
    assert!(cache.read_today(ConnectionMode::Direct).unwrap().is_none());
    assert!(cache.read_today(ConnectionMode::WebVpn).unwrap().is_none());
}

#[tokio::test]
async fn 同号重登后旧希冀扫描不写入内联详情或发布终态() {
    let root = test_root("judge_relogin_fence");
    let state = V2MockState::default();
    state.judge_inline_detail.store(true, Ordering::SeqCst);
    state.judge_assignment_count.store(5, Ordering::SeqCst);
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    let started = Arc::new(Notify::new());
    let resume = Arc::new(Notify::new());
    *state.judge_last_detail_delay.lock().unwrap() = Some((started.clone(), resume.clone()));
    let mut events = client.subscribe_events();
    let scan = Box::pin(client.scan_judge(true, true));
    let renew = async {
        started.notified().await;
        client
            .login_required_route(ConnectionMode::Direct, login_input())
            .await
            .unwrap();
        resume.notify_one();
    };
    let (result, ()) = tokio::time::timeout(Duration::from_secs(3), async {
        tokio::join!(scan, Box::pin(renew))
    })
    .await
    .unwrap();
    assert_eq!(
        result.unwrap_err().error.code,
        ErrorCode::AuthenticationRequired
    );
    for query in [
        CacheQuery::JudgeSummaries {
            include_expired: true,
        },
        CacheQuery::JudgeDetail {
            course_id: "101".into(),
            assignment_id: "1".into(),
        },
    ] {
        assert!(client.read_cached_query(query).unwrap().is_none());
    }
    while let Some(event) = events.try_recv() {
        assert!(
            !matches!(event, CoreEvent::ResourceUpdated { batch_final: true, ref resource, .. } if resource == "judge")
        );
    }
}

#[tokio::test]
async fn 公开登录切号使旧库失活且新资料不写入旧库() {
    use ubaa_core::facade::{DualLoginInput, LoginReadiness};
    let root = test_root("explicit_switch_unbind");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    let login = |name: &str| DualLoginInput {
        username: name.into(),
        password: SecretValue::new("fixture-password"),
    };
    assert_eq!(
        client.login(login(ACCOUNT)).await.unwrap().readiness,
        LoginReadiness::AllReady
    );
    let open = || {
        OfflineRepository::open(
            &root,
            CACHE_ACCOUNT,
            CacheKey::new([5; 32]),
            CacheLimits::default(),
        )
        .unwrap()
    };
    client.bind_sqlite_repository(open());
    client.get_user_info().await.unwrap();
    let mut observer = open();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::DisplayProfile,
    };
    let now = chrono::Utc::now().timestamp();
    let original = observer.read(&scope, now).unwrap().unwrap().payload;
    state.switch_to_other_account.store(true, Ordering::SeqCst);
    state.direct_valid.store(false, Ordering::SeqCst);
    state.webvpn_valid.store(false, Ordering::SeqCst);
    assert_eq!(
        client
            .login(login("synthetic-other"))
            .await
            .unwrap()
            .readiness,
        LoginReadiness::AllReady
    );
    assert_eq!(
        client
            .get_user_info()
            .await
            .unwrap()
            .data
            .school_id
            .as_deref(),
        Some("synthetic-other")
    );
    assert!(observer.begin_fence().is_err());
    observer.activate().unwrap();
    assert_eq!(
        observer.read(&scope, now).unwrap().unwrap().payload,
        original
    );
}

#[tokio::test]
async fn 交互双路同一别名出现不同规范学工号仅保留一条路线() {
    use ubaa_core::facade::{DualLoginInput, LoginReadiness};
    let root = test_root("interactive_alias_conflict");
    let state = V2MockState::default();
    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    state.same_alias.store(true, Ordering::SeqCst);
    let (client, _, sessions) = make_client(&root, state, NetworkState::Campus);
    let preparation = client
        .prepare_interactive_login(ACCOUNT.into())
        .await
        .unwrap();
    let outcome = client
        .submit_interactive_login(
            &preparation.login,
            DualLoginInput {
                username: ACCOUNT.into(),
                password: SecretValue::new("fixture-password"),
            },
            vec![],
        )
        .await
        .unwrap();
    assert_eq!(outcome.readiness, LoginReadiness::Partial);
    assert_eq!(client.active_routes(), [ConnectionMode::Direct]);
    assert!(sessions.load_dual().unwrap().unwrap().webvpn().is_none());
}

#[tokio::test]
async fn 已绑sqlite的归属不会被恢复用户名或异号回退覆盖() {
    let root = test_root("sqlite_fallback_owner");
    let state = V2MockState::default();
    let (initial, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        initial
            .login_required_route(route, login_input())
            .await
            .unwrap();
    }
    drop(initial);
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    client.remember_account_username(ACCOUNT);
    client.bind_sqlite_repository(
        OfflineRepository::open(
            &root,
            CACHE_ACCOUNT,
            CacheKey::new([7; 32]),
            CacheLimits::default(),
        )
        .unwrap(),
    );
    client.remember_account_username("synthetic-other");
    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    state.direct_zero_byte_fail.store(true, Ordering::SeqCst);
    let before = state.uc_userinfo_calls.load(Ordering::SeqCst);
    let error = client.get_user_info().await.unwrap_err();
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(state.uc_userinfo_calls.load(Ordering::SeqCst), before);
    assert!(
        client
            .read_cached_query(CacheQuery::DisplayProfile)
            .unwrap()
            .is_none()
    );
}

#[tokio::test]
async fn 门锁固定网关发现异号时拒绝读取() {
    use ubaa_core::facade::testing::set_route_pin;
    let root = test_root("lock_display_owner");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    client
        .login_required_route(ConnectionMode::WebVpn, login_input())
        .await
        .unwrap();
    drop(client);
    let (client, _, sessions) = make_client(&root, state.clone(), NetworkState::Campus);
    client.remember_account_username(ACCOUNT);
    set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let lease = client.open_cgyy_lock_display().unwrap();
    state.webvpn_other_identity.store(true, Ordering::SeqCst);
    let error = client.read_cgyy_lock_display(&lease).await.unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("identity_mismatch")
    );
    assert!(
        sessions
            .load_dual()
            .unwrap()
            .is_none_or(|snapshot| snapshot.webvpn().is_none())
    );
}

#[tokio::test]
async fn 同一学工号以sso别名重新登录保留显式校区() {
    use ubaa_core::facade::{CampusPreference, DualLoginInput, LoginReadiness};
    let root = test_root("same_account_alias_preference");
    let state = V2MockState::default();
    state.switch_to_other_account.store(true, Ordering::SeqCst);
    state.same_alias.store(true, Ordering::SeqCst);
    let (client, _, _) = make_client(&root, state, NetworkState::Campus);
    let login = |username: &str| DualLoginInput {
        username: username.into(),
        password: SecretValue::new("fixture-password"),
    };
    let initial = client.login(login("synthetic-other")).await.unwrap();
    assert_eq!(initial.readiness, LoginReadiness::AllReady);
    client.set_campus_preference(CampusPreference::Hangzhou);
    let relogin = client.login(login(ACCOUNT)).await.unwrap();
    assert_eq!(relogin.readiness, LoginReadiness::AllReady);
    assert_eq!(
        relogin.profile.unwrap().school_id.as_deref(),
        Some("synthetic-other")
    );
    assert_eq!(
        client.account_scope().campus_preference,
        CampusPreference::Hangzhou
    );
}

#[tokio::test]
async fn 校外命令在实际直连路线核对账号并同代次复用() {
    use ubaa_core::facade::testing::{RouteConfig, set_test_route_config};
    use ubaa_core::facade::with_command_route_owner;

    let root = test_root("command-direct-owner");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    drop(client);
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::OffCampus);
    set_test_route_config(
        &client,
        RouteConfig::parse("[route]\ndefault = \"auto\"\n[route.features]\ncgyy = \"direct\"\n")
            .unwrap(),
    );
    state.identity_checks.store(0, Ordering::SeqCst);
    with_command_route_owner(ACCOUNT.into(), async {
        for _ in 0..2 {
            assert_eq!(
                client.cgyy_orders(0, 20).await.unwrap().resolution.mode,
                ConnectionMode::Direct,
            );
        }
    })
    .await;
    assert_eq!(state.identity_checks.load(Ordering::SeqCst), 1);
}
