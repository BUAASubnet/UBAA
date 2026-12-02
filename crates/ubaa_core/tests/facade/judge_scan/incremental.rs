use super::*;
use ubaa_core::facade::{
    CacheCompleteness, CachePayload, CacheQuery, CacheScope, JudgeAssignmentKey, JudgeRefreshBatch,
    JudgeRefreshOptions, OfflineRepository,
};

async fn refresh(client: &mut UbaaClient, cache: &OfflineCache) -> i64 {
    let mut plan = client
        .begin_judge_refresh(
            cache,
            JudgeRefreshOptions {
                refresh_indices: true,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    loop {
        let batch = client.next_judge_refresh(&mut plan).await.unwrap();
        assert_eq!(batch.save_error, None);
        if batch.batch.finished {
            assert!(batch.batch.complete, "合法缓存详情复用后仍是完整集合");
            return batch.summary_fetched_at;
        }
    }
}

async fn course_a_index(
    client: &mut UbaaClient,
    cache: &OfflineCache,
    options: JudgeRefreshOptions,
) -> JudgeRefreshBatch {
    let mut plan = client.begin_judge_refresh(cache, options).await.unwrap();
    let mut index = None;
    loop {
        let batch = client.next_judge_refresh(&mut plan).await.unwrap();
        assert_eq!(batch.save_error, None);
        let finished = batch.batch.finished;
        if finished {
            assert!(batch.batch.complete);
        }
        if batch.batch.kind == JudgeScanKind::Assignments
            && batch.batch.course_id.as_deref() == Some("12")
        {
            index = Some(batch);
        }
        if finished {
            return index.unwrap();
        }
    }
}

fn age_course_a_index(cache: &OfflineCache, repo: &mut OfflineRepository, age: i64, ttl: i64) {
    let now = chrono::Utc::now().timestamp();
    let at = now - age;
    let index_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::JudgeAssignments {
            course_id: "12".into(),
        },
    };
    let index = cache.read(&index_scope, now).unwrap().unwrap();
    let ticket = repo.begin_read(index_scope.clone()).unwrap();
    repo.publish(&ticket, index.payload, at, CacheCompleteness::Complete)
        .unwrap();
    let index = cache.read(&index_scope, now).unwrap().unwrap();
    let review_scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::JudgeCourseReview {
            course_id: "12".into(),
        },
    };
    let mut review = cache.read(&review_scope, now).unwrap().unwrap();
    let CachePayload::JudgeCourseReview(metadata) = &mut review.payload else {
        panic!("需要完整课程复查记录");
    };
    metadata.index_revision = index.revision;
    metadata.index_checked_at = at;
    metadata.next_index_check_at = at + ttl;
    let ticket = repo.begin_read(review_scope).unwrap();
    repo.publish(&ticket, review.payload, at, CacheCompleteness::Complete)
        .unwrap();
}

async fn verify_automatic_index_review(empty: bool, ttl: i64) {
    let (root, mut client, cache, transport) = setup(&format!("judge-index-ttl-{empty}"));
    transport.empty_course.store(empty, Ordering::SeqCst);
    let initial = course_a_index(&mut client, &cache, JudgeRefreshOptions::default()).await;
    assert!(!initial.reused);
    assert_eq!(initial.batch.assignments.is_empty(), empty);
    let review = cache
        .read(
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::JudgeCourseReview {
                    course_id: "12".into(),
                },
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(review.completeness, CacheCompleteness::Complete);
    let CachePayload::JudgeCourseReview(metadata) = review.payload else {
        panic!("需要完整课程复查记录");
    };
    assert_eq!(metadata.all_items_historical, empty);
    assert_eq!(metadata.summaries.is_empty(), empty);

    let mut repo = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    age_course_a_index(&cache, &mut repo, ttl - 60, ttl);
    let fresh = course_a_index(&mut client, &cache, JudgeRefreshOptions::default()).await;
    assert!(fresh.reused, "索引在复查期限内可复用");
    assert_eq!(fresh.batch.assignments, initial.batch.assignments);
    assert_eq!(
        metadata.next_index_check_at - metadata.index_checked_at,
        ttl
    );

    age_course_a_index(&cache, &mut repo, ttl + 60, ttl);
    let expired = course_a_index(&mut client, &cache, JudgeRefreshOptions::default()).await;
    assert!(!expired.reused, "到达复查期限后须读取新索引");

    for options in [
        JudgeRefreshOptions {
            refresh_indices: true,
            ..Default::default()
        },
        JudgeRefreshOptions {
            full_refresh: true,
            ..Default::default()
        },
        JudgeRefreshOptions {
            preferred_course: Some("12".into()),
            ..Default::default()
        },
        JudgeRefreshOptions {
            current_assignment: Some(JudgeAssignmentKey {
                course_id: "12".into(),
                assignment_id: "101".into(),
            }),
            ..Default::default()
        },
    ] {
        let forced = course_a_index(&mut client, &cache, options).await;
        assert!(!forced.reused, "显式刷新仍重新读取索引");
    }
    drop((repo, client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 在读课程索引自动复用三十分钟() {
    verify_automatic_index_review(false, 30 * 60).await;
}

#[tokio::test]
async fn 空课程完整保存并自动复用一天() {
    verify_automatic_index_review(true, 24 * 3600).await;
}

// 直接回填取得时间，模拟正常刷新间隔，不等待墙钟或延长请求期限。
fn age_details(root: &std::path::Path, cache: &OfflineCache, age: i64, due: Option<&str>) -> i64 {
    let at = chrono::Utc::now().timestamp() - age;
    let mut repository = OfflineRepository::open(
        root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    for (course, assignment) in [("12", "101"), ("12", "102"), ("13", "201")] {
        let record = cache
            .read_judge_detail(ConnectionMode::Direct, course.into(), assignment.into())
            .unwrap()
            .unwrap();
        let CachePayload::JudgeDetail(mut detail) = record.payload else {
            panic!("必须存在完整详情");
        };
        detail.due_time = due.map(str::to_owned);
        let ticket = repository.begin_read(record.scope).unwrap();
        repository
            .publish(
                &ticket,
                CachePayload::JudgeDetail(detail),
                at,
                CacheCompleteness::Complete,
            )
            .unwrap();
    }
    at
}

fn deadline_after(seconds: i64) -> String {
    (chrono::Utc::now() + chrono::Duration::seconds(seconds) + chrono::Duration::hours(8))
        .format("%Y-%m-%d %H:%M:%S")
        .to_string()
}

#[test]
fn 列表未变在正常刷新间隔后不读详情且保留详情核验时间() {
    let (root, mut client, cache, transport) = setup("judge-incremental-unchanged");
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            refresh(&mut client, &cache).await;
            let old_at = age_details(&root, &cache, 300, Some(&deadline_after(7 * 86400)));
            let before = detail_request_count(&transport);
            let summary_at = refresh(&mut client, &cache).await;
            assert_eq!(
                detail_request_count(&transport) - before,
                0,
                "未变列表不能重复下载详情"
            );
            assert_eq!(summary_at, old_at);
            let detail = cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                .unwrap()
                .unwrap();
            assert_eq!(detail.fetched_at, old_at);
            assert_eq!(detail.last_verified_at, old_at);
            let index = cache
                .read(
                    &CacheScope {
                        route: ConnectionMode::Direct,
                        query: CacheQuery::JudgeAssignments {
                            course_id: "12".into(),
                        },
                    },
                    chrono::Utc::now().timestamp(),
                )
                .unwrap()
                .unwrap();
            assert!(
                index.last_verified_at > old_at,
                "列表与详情的核验时间分别保留"
            );
            let summary = cache
                .read_judge(ConnectionMode::Direct, false)
                .unwrap()
                .unwrap();
            assert_eq!(summary.completeness, CacheCompleteness::Complete);
            assert!(summary.last_attempt_succeeded);
            assert_eq!(summary.fetched_at, old_at);
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 新增项只读该项详情_同编号标题变化只重读变化项() {
    for changed_title in [false, true] {
        let (root, mut client, cache, transport) =
            setup(&format!("judge-incremental-change-{changed_title}"));
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                refresh(&mut client, &cache).await;
                age_details(&root, &cache, 300, Some(&deadline_after(7 * 86400)));
                if changed_title {
                    transport.rename_assignment.store(true, Ordering::SeqCst);
                } else {
                    transport.add_assignment.store(true, Ordering::SeqCst);
                }
                let before = transport.requests.lock().unwrap().len();
                refresh(&mut client, &cache).await;
                let requested: Vec<_> = transport.requests.lock().unwrap()[before..]
                    .iter()
                    .filter(|request| request.url.contains("assignID="))
                    .map(|request| request.url.clone())
                    .collect();
                assert_eq!(requested.len(), 1, "仅新增或列表变化的项目需要详情");
                assert!(requested[0].ends_with(if changed_title {
                    "assignID=101"
                } else {
                    "assignID=103"
                }));
                if changed_title {
                    let record = cache
                        .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                        .unwrap()
                        .unwrap();
                    let CachePayload::JudgeDetail(detail) = record.payload else {
                        panic!("需要完整详情");
                    };
                    assert_eq!(detail.title, "Task A1 updated");
                }
            });
        drop((client, cache));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 列表不可见变化按期限兜底_临近截止与未知截止缩短期限() {
    for (label, age, deadline, expected) in [
        ("normal-valid", 6 * 3600 - 60, Some(Ok(7 * 86400)), 0),
        ("normal-expired", 6 * 3600 + 1, Some(Ok(7 * 86400)), 3),
        ("near-valid", 14 * 60, Some(Ok(3600)), 0),
        ("near-expired", 15 * 60 + 1, Some(Ok(3600)), 3),
        ("recently-due", 15 * 60 + 1, Some(Ok(-3600)), 3),
        ("unknown", 15 * 60 + 1, None, 3),
        (
            "invalid-deadline",
            15 * 60 + 1,
            Some(Err("2026-02-30 00:00:00")),
            3,
        ),
        ("outside-near-window", 30 * 60, Some(Ok(86400 + 60)), 0),
        ("inside-near-window", 30 * 60, Some(Ok(86400 - 60)), 3),
    ] {
        let (root, mut client, cache, transport) = setup(&format!("judge-incremental-{label}"));
        tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap()
            .block_on(async {
                refresh(&mut client, &cache).await;
                // 每项准备完成后再确定截止时间，前面用例的耗时不占用本项边界余量。
                let due = deadline.map(|value| match value {
                    Ok(seconds) => deadline_after(seconds),
                    Err(text) => text.to_owned(),
                });
                age_details(&root, &cache, age, due.as_deref());
                let before = detail_request_count(&transport);
                refresh(&mut client, &cache).await;
                assert_eq!(
                    detail_request_count(&transport) - before,
                    expected,
                    "{label}"
                );
            });
        drop((client, cache));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn 详情上次核对失败时即使列表未变也重新读取该项() {
    let (root, mut client, cache, transport) = setup("judge-incremental-failed-attempt");
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            refresh(&mut client, &cache).await;
            age_details(&root, &cache, 300, Some(&deadline_after(7 * 86400)));
            let mut repository = OfflineRepository::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                CacheKey::new([9; 32]),
                CacheLimits::default(),
            )
            .unwrap();
            let ticket = repository
                .begin_read(CacheScope {
                    route: ConnectionMode::Direct,
                    query: CacheQuery::JudgeDetail {
                        course_id: "12".into(),
                        assignment_id: "101".into(),
                    },
                })
                .unwrap();
            repository
                .record_failure(&ticket, chrono::Utc::now().timestamp())
                .unwrap();
            let before = transport.requests.lock().unwrap().len();
            refresh(&mut client, &cache).await;
            let requests = transport.requests.lock().unwrap();
            let details: Vec<_> = requests[before..]
                .iter()
                .filter(|request| request.url.contains("assignID="))
                .collect();
            assert_eq!(details.len(), 1);
            assert!(details[0].url.ends_with("assignID=101"));
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 主动刷新在列表未变且详情未过期时重新核验状态() {
    let (root, mut client, cache, transport) = setup("judge-active-refresh");
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            refresh(&mut client, &cache).await;
            age_details(&root, &cache, 60, Some(&deadline_after(7 * 86400)));
            let mut repository = OfflineRepository::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                CacheKey::new([9; 32]),
                CacheLimits::default(),
            )
            .unwrap();
            let mut record = cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                .unwrap()
                .unwrap();
            if let CachePayload::JudgeDetail(detail) = &mut record.payload {
                detail.submitted_count = 0;
                detail.submission_status = ubaa_core::facade::JudgeSubmissionStatus::Unsubmitted;
            }
            let ticket = repository.begin_read(record.scope).unwrap();
            repository
                .publish(
                    &ticket,
                    record.payload,
                    chrono::Utc::now().timestamp(),
                    CacheCompleteness::Complete,
                )
                .unwrap();
            let before = detail_request_count(&transport);
            let mut plan = client
                .begin_judge_refresh(
                    &cache,
                    JudgeRefreshOptions {
                        refresh_indices: true,
                        detail_refresh: ubaa_core::facade::JudgeDetailRefresh::RefreshActive,
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            loop {
                let batch = client.next_judge_refresh(&mut plan).await.unwrap();
                if batch.batch.finished {
                    assert!(batch.batch.complete);
                    break;
                }
            }
            assert_eq!(detail_request_count(&transport) - before, 3);
            let record = cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                .unwrap()
                .unwrap();
            let CachePayload::JudgeDetail(detail) = record.payload else {
                panic!("详情必须保存");
            };
            assert_eq!(detail.submitted_count, 2);
            assert_eq!(
                detail.submission_status,
                ubaa_core::facade::JudgeSubmissionStatus::Partial
            );
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 主动刷新保留有效历史详情但发现历史课程的新作业() {
    let (root, mut client, cache, transport) = setup("judge-active-history");
    transport.historical_details.store(true, Ordering::SeqCst);
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            refresh(&mut client, &cache).await;
            transport.add_assignment.store(true, Ordering::SeqCst);
            let before = detail_request_count(&transport);
            for full_refresh in [false, true] {
                let mut plan = client
                    .begin_judge_refresh(
                        &cache,
                        JudgeRefreshOptions {
                            refresh_indices: true,
                            detail_refresh: ubaa_core::facade::JudgeDetailRefresh::RefreshActive,
                            full_refresh,
                            ..Default::default()
                        },
                    )
                    .await
                    .unwrap();
                loop {
                    let batch = client.next_judge_refresh(&mut plan).await.unwrap();
                    if batch.batch.finished {
                        assert!(batch.batch.complete);
                        break;
                    }
                }
                assert_eq!(
                    detail_request_count(&transport) - before,
                    if full_refresh { 5 } else { 1 }
                );
            }
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 同课程优先核验未提交作业而不是已提交作业() {
    let (root, mut client, cache, transport) = setup("judge-active-order");
    transport.semester_details.store(true, Ordering::SeqCst);
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            refresh(&mut client, &cache).await;
            let mut repository = OfflineRepository::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                CacheKey::new([9; 32]),
                CacheLimits::default(),
            )
            .unwrap();
            // 同时更新摘要与课程复查投影，模拟之前已完整读取的真实提交状态。
            for query in [
                CacheQuery::JudgeSummaries {
                    include_expired: false,
                },
                CacheQuery::JudgeCourseReview {
                    course_id: "12".into(),
                },
            ] {
                let scope = CacheScope {
                    route: ConnectionMode::Direct,
                    query,
                };
                let mut record = cache
                    .read(&scope, chrono::Utc::now().timestamp())
                    .unwrap()
                    .unwrap();
                let items = match &mut record.payload {
                    CachePayload::JudgeSummaries(items) => items,
                    CachePayload::JudgeCourseReview(review) => &mut review.summaries,
                    _ => unreachable!(),
                };
                for item in items {
                    item.submission_status = if item.assignment_id == "101" {
                        ubaa_core::facade::JudgeSubmissionStatus::Submitted
                    } else {
                        ubaa_core::facade::JudgeSubmissionStatus::Unsubmitted
                    };
                    item.due_time = Some(deadline_after(86400));
                }
                let ticket = repository.begin_read(scope).unwrap();
                repository
                    .publish(
                        &ticket,
                        record.payload,
                        chrono::Utc::now().timestamp(),
                        CacheCompleteness::Complete,
                    )
                    .unwrap();
            }
            let before = transport.requests.lock().unwrap().len();
            let mut plan = client
                .begin_judge_refresh(
                    &cache,
                    JudgeRefreshOptions {
                        refresh_indices: true,
                        detail_refresh: ubaa_core::facade::JudgeDetailRefresh::RefreshActive,
                        ..Default::default()
                    },
                )
                .await
                .unwrap();
            loop {
                if client
                    .next_judge_refresh(&mut plan)
                    .await
                    .unwrap()
                    .batch
                    .finished
                {
                    break;
                }
            }
            let requests = transport.requests.lock().unwrap();
            let details: Vec<_> = requests[before..]
                .iter()
                .filter(|r| r.url.contains("assignID=10"))
                .collect();
            assert!(details[0].url.ends_with("assignID=102"));
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 无持久缓存的主动刷新仍绕过活跃详情的内存缓存() {
    let (root, mut client, cache, transport) = setup("judge-active-online");
    transport.semester_details.store(true, Ordering::SeqCst);
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            for detail_refresh in [
                ubaa_core::facade::JudgeDetailRefresh::ReuseFresh,
                ubaa_core::facade::JudgeDetailRefresh::RefreshActive,
            ] {
                let before = detail_request_count(&transport);
                let mut plan = client
                    .begin_judge_online(ubaa_core::facade::JudgeOnlineOptions {
                        refresh_indices: true,
                        detail_refresh,
                        ..Default::default()
                    })
                    .await
                    .unwrap();
                loop {
                    if client
                        .next_judge_online(&mut plan)
                        .await
                        .unwrap()
                        .batch
                        .finished
                    {
                        break;
                    }
                }
                assert_eq!(detail_request_count(&transport) - before, 3);
            }
        });
    drop((client, cache));
    std::fs::remove_dir_all(root).unwrap();
}
