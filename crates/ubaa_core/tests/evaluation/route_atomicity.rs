use super::evaluation_support::{
    EvaluationMock, FinalReply, ReviseReply, count_path, runtime, two_course_request, two_courses,
};
use super::*;
use ubaa_core::facade::{AccountKey, CacheLimits, CoreEvent, OfflineCache};

#[test]
fn evaluation_cache_only_requests_readback_for_batch_with_possible_changes() {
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
            "eval-readback-timeout",
            vec![FinalReply::TransportFailure],
            1,
            true,
        ),
        (
            "eval-readback-network",
            vec![FinalReply::NetworkFailure],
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
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        save_both_routes(&store);
        let mut scenario = two_courses();
        scenario.final_replies = replies;
        let transport = EvaluationMock::new(scenario);
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            TestProbe::Never,
        )
        .unwrap();
        let cache = OfflineCache::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            "fixture-user",
            &AccountKey::from_bytes([5; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        client.bind_offline_cache(&cache).unwrap();
        client.remember_account_username("TEST-0001");
        let rt = runtime();
        rt.block_on(client.scan_evaluation()).unwrap();
        assert!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .is_some()
        );
        let mut events = client.subscribe_events();
        let result = rt
            .block_on(client.evaluation_submit_courses(two_course_request()))
            .unwrap();
        assert_eq!(result.data.items.len(), 2);
        let readbacks = count_refreshes(&mut events);
        assert_eq!(readbacks, usize::from(should_reconcile), "{label}");
        assert_eq!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: ubaa_core::facade::CacheQuery::EvaluationCurrent
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .is_none(),
            should_reconcile,
            "{label}"
        );
        assert_eq!(count_path(&transport, "submitSaveEvaluation"), posts);
        drop((client, cache));
        std::fs::remove_dir_all(root).unwrap();
    }
}

fn count_refreshes(events: &mut ubaa_core::facade::CoreEventReceiver) -> usize {
    let mut readbacks = 0;
    while let Some(event) = events.try_recv() {
        match event {
            CoreEvent::ResourceNeedsRefresh {
                resource,
                mutation_seq,
            } => {
                assert!(mutation_seq.is_some());
                assert_eq!(resource, "evaluation");
                readbacks += 1;
            }
            CoreEvent::ResourceUpdated { resource, .. } => panic!("意外缓存更新：{resource}"),
            CoreEvent::RequestL0bCredential { .. }
            | CoreEvent::AuthNeedsInteraction { .. }
            | CoreEvent::SessionChanged { .. }
            | CoreEvent::ScheduleImportProgress { .. }
            | CoreEvent::EvaluationSubmitProgress { .. } => {}
        }
    }
    readbacks
}

#[test]
fn 首门成功后第二门鉴权失败不重放整批并通知核对() {
    let root = test_root("auth-after-first-final");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    save_both_routes(&store);
    let mut scenario = two_courses();
    scenario.revise_replies = vec![ReviseReply::Success, ReviseReply::AuthenticationFailure];
    let transport = EvaluationMock::new(scenario);
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::default()),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let mut events = client.subscribe_events();
    let result = runtime().block_on(client.evaluation_submit_courses(two_course_request()));
    assert_eq!(
        result.unwrap_err().error.code,
        ErrorCode::AuthenticationRequired
    );
    assert_eq!(
        count_path(&transport, "listObtainPersonnelEvaluationTasks"),
        1
    );
    assert_eq!(count_path(&transport, "submitSaveEvaluation"), 1);
    let mut refreshes = 0;
    while let Some(event) = events.try_recv() {
        if let CoreEvent::ResourceNeedsRefresh { resource, .. } = event {
            assert_eq!(resource, "evaluation");
            refreshes += 1;
        }
    }
    assert_eq!(refreshes, 1);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn expected_route_mismatch_is_rejected_before_http() {
    let root = test_root("route-mismatch");
    let _ = std::fs::remove_dir_all(&root);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    save_both_routes(&store);
    let direct_calls = Arc::new(AtomicUsize::new(0));
    let webvpn_calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(Arc::clone(&direct_calls)),
        CountingTransport(Arc::clone(&webvpn_calls)),
        store,
        Some(ubaa_core::facade::ConnectionMode::WebVpn),
        TestProbe::Never,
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
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        save_both_routes(&store);
        let direct_calls = Arc::new(AtomicUsize::new(0));
        let webvpn_calls = Arc::new(AtomicUsize::new(0));
        let client = UbaaClient::with_routing(
            CountingTransport(Arc::clone(&direct_calls)),
            CountingTransport(Arc::clone(&webvpn_calls)),
            store,
            Some(ubaa_core::facade::ConnectionMode::WebVpn),
            TestProbe::Never,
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
