use super::*;

#[test]
fn evaluation_cache_only_requests_readback_for_batch_with_possible_changes() {
    use super::evaluation_support::{EvaluationMock, FinalReply, Scenario, course_row, runtime};
    use ubaa_core::facade::{CacheKey, CacheLimits, CoreEvent, OfflineRepository};

    for (label, replies, posts, should_reconcile) in [
        (
            "eval-readback-partial",
            vec![FinalReply::Success, FinalReply::Failure],
            2,
            true,
        ),
        (
            "eval-readback-unknown",
            vec![FinalReply::Ambiguous],
            1,
            true,
        ),
        (
            "eval-readback-rejected",
            vec![FinalReply::Failure, FinalReply::Failure],
            2,
            false,
        ),
    ] {
        let root = test_root(label);
        let store = FileSessionStore::new(&root).unwrap();
        save_both_routes(&store);
        let mut scenario = Scenario::one_course();
        scenario.course_rounds[0].push(course_row(
            "course-2",
            Some("teacher-2"),
            &serde_json::json!(0),
        ));
        scenario.final_replies = replies;
        let transport = EvaluationMock::new(scenario);
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
            NeverProbe,
        )
        .unwrap();
        client.bind_sqlite_repository(
            OfflineRepository::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                CacheKey::new([5; 32]),
                CacheLimits::default(),
            )
            .unwrap(),
        );
        let mut events = client.subscribe_events();
        let result = runtime()
            .block_on(
                client.evaluation_submit_courses(EvaluationSubmitCoursesRequest {
                    targets: vec![
                        evaluation_support::target("course-1", Some("teacher-1")),
                        evaluation_support::target("course-2", Some("teacher-2")),
                    ],
                }),
            )
            .unwrap();
        assert_eq!(result.data.items.len(), 2);
        let mut readbacks = 0;
        while let Some(event) = events.try_recv() {
            match event {
                CoreEvent::ResourceNeedsRefresh { resource, .. } => {
                    assert_eq!(resource, "evaluation");
                    readbacks += 1;
                }
                CoreEvent::ResourceUpdated { resource, .. } => panic!("意外缓存更新：{resource}"),
                CoreEvent::RequestL0bCredential { .. }
                | CoreEvent::AuthNeedsInteraction { .. }
                | CoreEvent::SessionChanged { .. }
                | CoreEvent::ScheduleImportProgress { .. } => {}
            }
        }
        assert_eq!(readbacks, usize::from(should_reconcile));
        assert_eq!(
            transport
                .requests()
                .iter()
                .filter(|request| request.url.contains("submitSaveEvaluation"))
                .count(),
            posts
        );
    }
}

#[test]
fn expected_route_mismatch_is_rejected_before_http() {
    let root = test_root("route-mismatch");
    let _ = std::fs::remove_dir_all(&root);
    let store = FileSessionStore::new(&root).unwrap();
    save_both_routes(&store);
    let direct_calls = Arc::new(AtomicUsize::new(0));
    let webvpn_calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(Arc::clone(&direct_calls)),
        CountingTransport(Arc::clone(&webvpn_calls)),
        store,
        RouteConfig::parse("[route]\ndefault = \"webvpn\"\n").unwrap(),
        NeverProbe,
    )
    .unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();

    let error =
        runtime
            .block_on(client.evaluation_submit_courses_if_route_matches(
                request(&["one"]),
                ConnectionMode::Direct,
            ))
            .expect_err("路线变化必须在 authority 和 final 请求前拒绝");

    assert_eq!(error.error.code, ErrorCode::InvalidInput);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(direct_calls.load(Ordering::SeqCst), 0);
    assert_eq!(webvpn_calls.load(Ordering::SeqCst), 0);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn empty_or_duplicate_targets_are_rejected_before_route_or_http() {
    for (label, request) in [
        (
            "empty-targets",
            EvaluationSubmitCoursesRequest {
                targets: Vec::new(),
            },
        ),
        (
            "duplicate-targets",
            EvaluationSubmitCoursesRequest {
                targets: vec![target("one"), target("one")],
            },
        ),
    ] {
        let root = test_root(label);
        let _ = std::fs::remove_dir_all(&root);
        let store = FileSessionStore::new(&root).unwrap();
        save_both_routes(&store);
        let direct_calls = Arc::new(AtomicUsize::new(0));
        let webvpn_calls = Arc::new(AtomicUsize::new(0));
        let client = UbaaClient::with_routing(
            CountingTransport(Arc::clone(&direct_calls)),
            CountingTransport(Arc::clone(&webvpn_calls)),
            store,
            RouteConfig::parse("[route]\ndefault = \"webvpn\"\n").unwrap(),
            NeverProbe,
        )
        .unwrap();

        let error = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(client.evaluation_submit_courses(request))
            .unwrap_err();

        assert_eq!(error.error.code, ErrorCode::InvalidInput);
        assert!(error.resolution.is_none());
        assert_eq!(direct_calls.load(Ordering::SeqCst), 0);
        assert_eq!(webvpn_calls.load(Ordering::SeqCst), 0);
        let _ = std::fs::remove_dir_all(root);
    }
}
