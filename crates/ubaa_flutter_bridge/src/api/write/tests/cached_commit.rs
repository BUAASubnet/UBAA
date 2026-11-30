use super::*;
use crate::api::offline::{BridgeCacheFailure, BridgeOfflineCache};
use ubaa_core::facade::{
    CacheCompleteness, CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope,
    CachedBykcCourse, CachedCgyyDayInfo, CachedCgyyOrder, CachedCgyyOrdersPage, ConnectionMode,
    OfflineRepository,
};
const ACCOUNT: &str = "0123456789abcdef0123456789abcdef";
fn scope(route: ConnectionMode, id: i64) -> CacheScope {
    CacheScope {
        route,
        query: CacheQuery::BykcDetail { course_id: id },
    }
}
pub(super) async fn cache(root: &Path) -> (BridgeOfflineCache, OfflineRepository) {
    let mut repo = OfflineRepository::open(
        root,
        ACCOUNT,
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    for (route, id) in [
        (ConnectionMode::Direct, 42),
        (ConnectionMode::Direct, 43),
        (ConnectionMode::WebVpn, 42),
    ] {
        let ticket = repo.begin_read(scope(route, id)).unwrap();
        repo.publish(
            &ticket,
            CachePayload::BykcDetail(CachedBykcCourse {
                id,
                ..Default::default()
            }),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    }
    let cache = BridgeOfflineCache::open(
        root.to_string_lossy().into(),
        ACCOUNT.into(),
        "synthetic".into(),
        vec![8; 32],
    )
    .await
    .unwrap();
    (cache, repo)
}
pub(super) async fn cgyy_cache(
    root: &Path,
    site_id: i32,
    date: &str,
    order_id: i32,
) -> (BridgeOfflineCache, OfflineRepository, [CacheScope; 6]) {
    let mut repo = OfflineRepository::open(
        root,
        ACCOUNT,
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let day = |site_id| {
        (
            CacheQuery::CgyyDay {
                site_id,
                date: date.into(),
            },
            CachePayload::CgyyDay(CachedCgyyDayInfo {
                venue_site_id: site_id,
                reservation_date: date.into(),
                ..Default::default()
            }),
        )
    };
    let detail = |id| {
        (
            CacheQuery::CgyyDetail { order_id: id },
            CachePayload::CgyyDetail(CachedCgyyOrder {
                id,
                ..Default::default()
            }),
        )
    };
    let scopes = [
        day(site_id),
        day(site_id + 1),
        detail(order_id),
        detail(order_id + 1),
        (
            CacheQuery::CgyyOrders { page: 0, size: 20 },
            CachePayload::CgyyOrders(CachedCgyyOrdersPage {
                size: 20,
                ..Default::default()
            }),
        ),
        (CacheQuery::CgyySites, CachePayload::CgyySites(vec![])),
    ]
    .map(|(query, payload)| {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        let ticket = repo.begin_read(scope.clone()).unwrap();
        repo.publish(&ticket, payload, 100, CacheCompleteness::Complete)
            .unwrap();
        assert!(repo.read(&scope, 100).unwrap().is_some());
        scope
    });
    let cache = BridgeOfflineCache::open(
        root.to_string_lossy().into(),
        ACCOUNT.into(),
        "synthetic".into(),
        vec![8; 32],
    )
    .await
    .unwrap();
    (cache, repo, scopes)
}

pub(super) fn assert_cgyy_cache_scope(
    repo: &mut OfflineRepository,
    scopes: &[CacheScope; 6],
    retained: &[CacheQuery],
) {
    for scope in scopes {
        assert_eq!(
            repo.read(scope, 200).unwrap().is_some(),
            retained.contains(&scope.query),
            "{scope:?}"
        );
    }
}

#[tokio::test]
async fn 单次提交成功或未知时失效两路线共享内容_不自动重发() {
    for unknown in [false, true] {
        let root = test_root("cache-commit");
        let store = seed_sessions(&root, true, false);
        let direct = MockTransport::new([
            bykc_login_request(),
            bykc_all_config_request(),
            signable_bykc_chosen_request(),
            bykc_all_config_request(),
            signable_bykc_chosen_request(),
            bykc_sign_write_request(
                if unknown { 500 } else { 200 },
                if unknown {
                    ""
                } else {
                    r#"{"status":"0","message":"ok"}"#
                },
            ),
        ]);
        let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
        install_core(
            &client,
            store,
            "[route]\ndefault=\"direct\"\n",
            direct.clone(),
            MockTransport::new([]),
        )
        .await;
        let (cache, mut repo) = cache(&root).await;
        let stale = repo.begin_read(scope(ConnectionMode::Direct, 42)).unwrap();
        let intent = client
            .prepare_bykc_sign_course(BridgeBykcSignCourseRequest {
                course_id: 42,
                lat: None,
                lng: None,
                sign_type: 1,
            })
            .await
            .unwrap();
        let result = client
            .commit_write_cached(&cache, intent.intent_id.clone())
            .await
            .unwrap();
        assert!(result.cache_error.is_none());
        if unknown {
            assert!(result.result.is_none());
            assert_eq!(result.error.unwrap().code, BridgeErrorCode::OutcomeUnknown);
        } else {
            assert!(result.error.is_none());
            assert!(result.result.as_ref().unwrap().success);
        }
        assert_eq!(
            repo.write_readback_hints().unwrap().len(),
            1,
            "Dart 尚未接收结果前，成功和未知结果均保留重启线索"
        );
        let hints = cache.write_readback_hints().await.unwrap();
        if unknown {
            assert_eq!(hints.len(), 1);
            assert!(matches!(
                hints[0].operation,
                BridgeWriteOperation::BykcSignCourse
            ));
            assert!(matches!(hints[0].route, BridgeConnectionMode::Direct));
            assert!(hints[0].started_at > 0);
        } else {
            assert_eq!(hints.len(), 1);
            cache
                .dismiss_write_readback(result.readback_hint_id.unwrap())
                .await
                .unwrap();
            assert_eq!(cache.write_readback_hints().await.unwrap().len(), 0);
        }
        assert!(
            repo.read(&scope(ConnectionMode::Direct, 42), 200)
                .unwrap()
                .is_none()
        );
        assert!(
            repo.read(&scope(ConnectionMode::Direct, 43), 200)
                .unwrap()
                .is_some()
        );
        assert!(
            repo.read(&scope(ConnectionMode::WebVpn, 42), 200)
                .unwrap()
                .is_none()
        );
        assert!(repo.validate_read(&stale).is_err());
        assert_eq!(
            client
                .commit_write_cached(&cache, intent.intent_id)
                .await
                .unwrap_err()
                .code,
            BridgeErrorCode::IntentExpired
        );
        direct.assert_exhausted().unwrap();
        assert_eq!(direct.requests().unwrap().len(), 6);
        client.dispose().await.unwrap();
        if unknown {
            let restarted = BridgeClient::open(root.to_string_lossy().into()).unwrap();
            assert_eq!(restarted.write_intents.lock().await.len(), 0);
            assert_eq!(cache.write_readback_hints().await.unwrap().len(), 1);
            cache
                .dismiss_write_readback(hints[0].id.clone())
                .await
                .unwrap();
            assert_eq!(cache.write_readback_hints().await.unwrap().len(), 0);
            restarted.dispose().await.unwrap();
        }
        drop((client, cache, repo));
        std::fs::remove_dir_all(root).unwrap();
    }
}
#[tokio::test]
async fn 本地缓存失效失败不改变学校提交成功且仍只消费一次() {
    let root = test_root("cache-commit-local-error");
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        bykc_login_request(),
        bykc_all_config_request(),
        signable_bykc_chosen_request(),
        bykc_all_config_request(),
        signable_bykc_chosen_request(),
        bykc_sign_write_request(200, r#"{"status":"0","message":"ok"}"#),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault=\"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;
    let (cache, repo) = cache(&root).await;
    let intent = client
        .prepare_bykc_sign_course(BridgeBykcSignCourseRequest {
            course_id: 42,
            lat: None,
            lng: None,
            sign_type: 1,
        })
        .await
        .unwrap();
    cache.deactivate().await.unwrap();
    let result = client
        .commit_write_cached(&cache, intent.intent_id)
        .await
        .unwrap();
    assert!(result.result.as_ref().unwrap().success);
    assert!(result.error.is_none());
    assert_eq!(result.cache_error, Some(BridgeCacheFailure::Inactive));
    direct.assert_exhausted().unwrap();
    assert_eq!(client.write_intents.lock().await.len(), 0);
    client.dispose().await.unwrap();
    drop((client, cache, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 提交结果保留实际路线且失效同一份业务缓存() {
    let root = test_root("cache-actual-route");
    let _store = seed_sessions(&root, true, false);
    let (cache, mut repo) = cache(&root).await;
    let result = super::super::cache::finish_cached_commit(
        Some(&cache),
        ubaa_core::facade::CacheInvalidation::Bykc { course_id: 42 },
        BridgeConnectionMode::Direct,
        Ok(super::super::BridgeWriteCommitResult {
            operation: BridgeWriteOperation::BykcSignCourse,
            success: true,
            message: "合成成功".into(),
            outcome_unknown: false,
            resolved_route: Some(BridgeConnectionMode::WebVpn),
            cgyy_receipt: None,
            ygdk_receipt: None,
            evaluation_result: None,
            spoc_receipt: None,
        }),
    )
    .await;
    assert!(result.cache_error.is_none());
    assert_eq!(cache.write_readback_hints().await.unwrap().len(), 0);
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 42), 200)
            .unwrap()
            .is_none()
    );
    assert!(
        repo.read(&scope(ConnectionMode::WebVpn, 42), 200)
            .unwrap()
            .is_none()
    );
    drop((cache, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 新入口仍实时拒绝变化资格_不清缓存或发送学校写入() {
    let root = test_root("cache-preflight-failure");
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        bykc_login_request(),
        bykc_all_config_request(),
        signable_bykc_chosen_request(),
        bykc_all_config_request(),
        denied_bykc_chosen_sign_request(),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault=\"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;
    let (cache, mut repo) = cache(&root).await;
    let intent = client
        .prepare_bykc_sign_course(BridgeBykcSignCourseRequest {
            course_id: 42,
            lat: None,
            lng: None,
            sign_type: 1,
        })
        .await
        .unwrap();
    let result = client
        .commit_write_cached(&cache, intent.intent_id)
        .await
        .unwrap();
    assert!(result.result.is_none());
    assert_ne!(result.error.unwrap().code, BridgeErrorCode::OutcomeUnknown);
    assert!(result.cache_error.is_none());
    assert!(
        repo.read(&scope(ConnectionMode::Direct, 42), 200)
            .unwrap()
            .is_some()
    );
    direct.assert_exhausted().unwrap();
    assert_eq!(direct.requests().unwrap().len(), 5);
    client.dispose().await.unwrap();
    drop((client, cache, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 评教部分成功或未知撤销旧集合_全部明确失败保留() {
    use super::super::{
        BridgeEvaluationBatchResult, BridgeEvaluationCourseOutcome as O,
        BridgeEvaluationCourseResult, BridgeWriteCommitResult,
    };
    use crate::api::read::BridgeEvaluationSubmitTarget;
    for (outcomes, changed) in [
        ([O::Success, O::Failure], true),
        ([O::Failure, O::Failure], false),
        ([O::OutcomeUnknown, O::Unattempted], true),
    ] {
        let root = test_root("cache-evaluation-partial");
        let _store = seed_sessions(&root, true, false);
        let (cache, mut repo) = cache(&root).await;
        let query = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::EvaluationCurrent,
        };
        let ticket = repo.begin_read(query.clone()).unwrap();
        repo.publish(
            &ticket,
            CachePayload::EvaluationCurrent(ubaa_core::facade::CachedEvaluationCourses::default()),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
        let unknown = outcomes.contains(&O::OutcomeUnknown);
        let batch = BridgeEvaluationBatchResult {
            success: false,
            outcome_unknown: unknown,
            items: outcomes
                .into_iter()
                .enumerate()
                .map(|(i, outcome)| BridgeEvaluationCourseResult {
                    target: BridgeEvaluationSubmitTarget {
                        rwid: "synthetic-task".into(),
                        wjid: "synthetic-question".into(),
                        kcdm: format!("course-{i}"),
                        bpdm: None,
                    },
                    course_name: "合成课程".into(),
                    outcome,
                    message: "合成结果".into(),
                })
                .collect(),
        };
        let result = Ok(BridgeWriteCommitResult {
            operation: BridgeWriteOperation::EvaluationSubmitCourses,
            success: false,
            message: "合成结果".into(),
            // 即使外层标志未覆盖子项，也必须保留任何未知项的核对线索。
            outcome_unknown: false,
            resolved_route: Some(BridgeConnectionMode::Direct),
            cgyy_receipt: None,
            ygdk_receipt: None,
            evaluation_result: Some(batch),
            spoc_receipt: None,
        });
        let (hint, error) = super::super::readback::begin_hint(
            Some(&cache),
            BridgeWriteOperation::EvaluationSubmitCourses,
            BridgeConnectionMode::Direct,
        )
        .await;
        assert!(error.is_none());
        assert!(
            super::super::readback::finish_hint(Some(&cache), hint, &result)
                .await
                .is_none()
        );
        assert_eq!(
            repo.write_readback_hints().unwrap().len(),
            usize::from(unknown)
        );
        let result = super::super::cache::finish_cached_commit(
            Some(&cache),
            ubaa_core::facade::CacheInvalidation::Evaluation,
            BridgeConnectionMode::Direct,
            result,
        )
        .await;
        assert!(result.cache_error.is_none());
        assert_eq!(repo.read(&query, 200).unwrap().is_none(), changed);
        assert!(!result.result.as_ref().unwrap().success);
        drop((cache, repo));
        std::fs::remove_dir_all(root).unwrap();
    }
}
