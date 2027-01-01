use super::*;

#[test]
fn aggregate_facade_opens_saved_routes_without_host_session_inspection() {
    let root = test_root("saved-routes");
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            None,
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
        ))
        .unwrap();

    let client = UbaaClient::open_with_options(ubaa_core::facade::ClientOptions {
        sessions: std::sync::Arc::new(store),
        ..Default::default()
    })
    .unwrap();

    assert_eq!(client.active_routes(), vec![ConnectionMode::WebVpn]);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn post_resolution_errors_keep_default_and_feature_diagnostics() {
    let root = test_root("routed-errors");
    let _ = std::fs::remove_dir_all(&root);
    std::fs::create_dir_all(&root).unwrap();
    std::fs::write(
        root.join("config.toml"),
        r#"
schema_version = 1
[route]
default = "webvpn"
[route.features]
schedule = "direct"
"#,
    )
    .unwrap();
    let client = UbaaClient::open(&root).unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let user = runtime.block_on(client.get_user_info()).unwrap_err();
    assert_eq!(user.error.code, ErrorCode::AuthenticationRequired);
    let user_resolution = user.resolution.expect("user route was resolved");
    assert_eq!(user_resolution.policy, RoutePolicy::Auto);

    let schedule = runtime.block_on(client.schedule_terms()).unwrap_err();
    assert_eq!(schedule.error.code, ErrorCode::AuthenticationRequired);
    let schedule_resolution = schedule.resolution.expect("schedule route was resolved");
    assert_eq!(schedule_resolution.policy, RoutePolicy::Auto);
    assert_eq!(schedule_resolution.mode, ConnectionMode::Direct);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn aggregate_facade_owns_one_cached_auto_probe() {
    let root = test_root("cached-probe");
    let _ = std::fs::remove_dir_all(&root);
    let calls = Arc::new(AtomicUsize::new(0));
    let requests = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(requests.clone()),
        CountingTransport(requests.clone()),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        None,
        CountingProbe(calls.clone()),
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    for _ in 0..2 {
        let error = runtime.block_on(client.get_user_info()).unwrap_err();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        let resolution = error.resolution.expect("auto route was resolved");
        assert_eq!(resolution.policy, RoutePolicy::Auto);
        assert_eq!(resolution.mode, ConnectionMode::Direct);
        assert_eq!(resolution.diagnostic.network, NetworkState::OffCampus);
    }
    assert_eq!(calls.load(Ordering::SeqCst), 1);
    assert_eq!(requests.load(Ordering::SeqCst), 0);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn routed_success_contains_the_core_default_resolution() {
    let root = test_root("routed-success");
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            None,
        ))
        .unwrap();
    let config = Some(ubaa_core::facade::ConnectionMode::Direct);
    let client = UbaaClient::with_routing(
        static_transport(HttpResponse::new(
            200,
            "https://uc.buaa.edu.cn/api/uc/userinfo",
            include_str!("../../../../fixtures/auth/userinfo-success.json")
                .as_bytes()
                .to_vec(),
        )),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        config,
        TestProbe::Never,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let routed = runtime.block_on(client.get_user_info()).unwrap();

    assert_eq!(routed.data.username.as_deref(), Some("fixture-user"));
    assert_eq!(routed.resolution.policy, RoutePolicy::Direct);
    assert_eq!(routed.resolution.mode, ConnectionMode::Direct);
    assert_eq!(routed.resolution.diagnostic.network, NetworkState::Unknown);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn aggregate_facade_exposes_safe_judge_diagnostics_with_route_resolution() {
    let root = test_root("judge-diagnostics");
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            None,
        ))
        .unwrap();
    let config = Some(ubaa_core::facade::ConnectionMode::Direct);
    let requests = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        empty_judge_transport(requests.clone()),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        config,
        TestProbe::Never,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let routed = runtime
        .block_on(client.judge_assignments_diagnostics(false))
        .unwrap();

    assert_eq!(routed.data.course_count, 0);
    assert_eq!(routed.data.raw_anchor_count, 0);
    assert_eq!(routed.data.filtered_unique_count, 0);
    assert_eq!(
        routed.data.summaries,
        [] as [ubaa_core::facade::JudgeAssignmentSummary; 0]
    );
    assert_eq!(routed.resolution.policy, RoutePolicy::Direct);
    assert_eq!(routed.resolution.mode, ConnectionMode::Direct);
    assert_eq!(requests.load(Ordering::SeqCst), 3);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn aggregate_facade_resolves_spoc_diagnostics_before_session_preflight() {
    let root = test_root("spoc-diagnostics-route");
    let _ = std::fs::remove_dir_all(&root);
    let requests = Arc::new(AtomicUsize::new(0));
    let config = None;
    let client = UbaaClient::with_routing(
        CountingTransport(requests.clone()),
        CountingTransport(requests.clone()),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        config,
        CountingProbe(Arc::new(AtomicUsize::new(0))),
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let error = runtime
        .block_on(client.spoc_assignments_diagnostics())
        .unwrap_err();

    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    let resolution = error.resolution.expect("SPOC route was resolved");
    assert_eq!(resolution.policy, RoutePolicy::Auto);
    assert_eq!(resolution.mode, ConnectionMode::Direct);
    assert_eq!(requests.load(Ordering::SeqCst), 0);
    let _ = std::fs::remove_dir_all(root);
}
