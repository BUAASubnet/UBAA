use super::*;
use crate::api::mirrors::ActionEligibility;

#[tokio::test]
async fn read_home_signin_cached_uses_compact_shanghai_date() {
    let root =
        ubaa_test_support::test_temp_dir("ubaa_bridge_signin_cached_date").expect("temp dir");
    let account_id = "0123456789abcdef0123456789abcdef".to_owned();
    let raw_key = [0x24u8; 32];
    let compact_today = super::super::methods::shanghai_date("%Y%m%d");
    assert_eq!(compact_today.len(), 8);
    assert!(compact_today.bytes().all(|b| b.is_ascii_digit()));

    let mut repo = core::OfflineRepository::open(
        &root,
        &account_id,
        &core::AccountKey::from_bytes(raw_key),
        core::CacheLimits::default(),
    )
    .unwrap();
    let signin_fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &signin_fence,
            &core::CacheScope {
                route: core::ConnectionMode::Direct,
                query: core::CacheQuery::SigninToday {
                    date: compact_today.clone(),
                },
            },
            core::CachePayload::SigninToday(vec![core::CachedSigninClass {
                course_id: "c-1".into(),
                course_name: "高等数学".into(),
                class_begin_time: "08:00".into(),
                class_end_time: "09:40".into(),
                sign_status: Some(1),
            }]),
            ubaa_core::facade::CacheObservation {
                source_at: 1000,
                attempted_at: 1000,
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    drop(repo);

    let opened = BridgeClient::open_account(
        root.to_string_lossy().into_owned(),
        account_id,
        "student-1".into(),
        raw_key.to_vec(),
    )
    .unwrap();
    let signin = opened
        .0
        .signin_today(BridgeReadMode::Cached)
        .await
        .expect("SigninToday compact date must pass CacheQuery validation")
        .expect("seeded SigninToday record should be returned");
    assert_eq!(signin.1.origin, super::super::BridgeReadOrigin::Cached);
    assert_eq!(signin.0[0].signin_eligibility, ActionEligibility::Unknown);
    assert!(signin.0[0].signin_target.is_none());
    assert_eq!(signin.0.len(), 1);
    assert_eq!(signin.0[0].course_id, "c-1");

    // ScheduleToday continues to use %Y-%m-%d without InvalidInput.
    assert!(
        opened
            .0
            .schedule_today(BridgeReadMode::Cached)
            .await
            .unwrap()
            .is_none()
    );

    opened.0.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 评教冷读保留成功条目与最近失败范围() {
    let root = ubaa_test_support::test_temp_dir("ubaa_bridge_evaluation_cached").unwrap();
    let account_id = "0123456789abcdef0123456789abcdef";
    let raw_key = [0x24; 32];
    let mut repo = core::OfflineRepository::open(
        &root,
        account_id,
        &core::AccountKey::from_bytes(raw_key),
        core::CacheLimits::default(),
    )
    .unwrap();
    let scope = core::CacheScope {
        route: core::ConnectionMode::Direct,
        query: core::CacheQuery::EvaluationCurrent,
    };
    let fence = repo.begin_fence().unwrap();
    for (mode, at) in [
        (core::CacheWriteMode::ReplaceComplete, 1000),
        (
            core::CacheWriteMode::MergeSubscopes(vec![core::SubscopeFailure {
                scope: "task:synthetic".into(),
                code: String::new(),
                message: String::new(),
            }]),
            1001,
        ),
    ] {
        let _ = repo
            .commit_with_fence(
                &fence,
                &scope,
                core::CachePayload::EvaluationCurrent(core::CachedEvaluationCourses {
                    courses: vec![core::CachedEvaluationCourse {
                        id: "course-1".into(),
                        kcmc: "合成课程".into(),
                        ..Default::default()
                    }],
                    ..Default::default()
                }),
                core::CacheObservation {
                    source_at: at,
                    attempted_at: at,
                },
                mode,
            )
            .unwrap();
    }
    drop(repo);

    let opened = BridgeClient::open_account(
        root.to_string_lossy().into_owned(),
        account_id.into(),
        "student-1".into(),
        raw_key.to_vec(),
    )
    .unwrap();
    let cached = opened
        .0
        .evaluation_courses(BridgeReadMode::Cached)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(cached.0.courses[0].id, "course-1");
    assert_eq!(cached.0.failed_scopes, ["task:synthetic"]);
    assert_eq!(cached.1.fetched_at, Some(1000));
    assert!(!cached.1.complete);
}
