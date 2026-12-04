use super::*;
use std::{future::Future, pin::Pin, task::Poll};
use ubaa_core::facade::testing::sso_fixture_response;
use ubaa_core::facade::{
    AcademicQuery, CacheCompleteness, CacheError, CachePayload, CacheQuery, CacheScope,
    JudgeDetailRefresh, JudgeRefreshOptions, JudgeSubmissionStatus, OfflineReadError,
    OfflineRepository, Term, Week,
};

#[derive(Clone, Default)]
pub(super) enum CalendarResponse {
    #[default]
    NoSelection,
    Ready,
    Unauthorized,
    NetworkFailure,
    Ambiguous,
    ClearCache(OfflineCache),
    Cancel(Arc<std::sync::atomic::AtomicBool>),
}

impl ScanTransport {
    pub(super) fn calendar_response(
        &self,
        request: &HttpRequest,
        url: &url::Url,
    ) -> Result<HttpResponse> {
        let mode = self.calendar.lock().unwrap().clone();
        let response = |status, body| sso_fixture_response(status, request.url.clone(), body);
        if url.path().ends_with("schoolCalendars.do") {
            let fixture = include_bytes!("../../../../../fixtures/readonly/schedule-terms.json");
            let body = match mode {
                CalendarResponse::NoSelection => br#"{"code":"0","datas":[]}"#.to_vec(),
                CalendarResponse::Ambiguous => {
                    let mut body: serde_json::Value = serde_json::from_slice(fixture).unwrap();
                    let mut second = body["datas"][0].clone();
                    second["itemCode"] = "2025-2026-2".into();
                    body["datas"].as_array_mut().unwrap().push(second);
                    serde_json::to_vec(&body).unwrap()
                }
                CalendarResponse::Cancel(cancelled) => {
                    cancelled.store(true, Ordering::SeqCst);
                    fixture.to_vec()
                }
                CalendarResponse::Ready
                | CalendarResponse::Unauthorized
                | CalendarResponse::NetworkFailure
                | CalendarResponse::ClearCache(_) => fixture.to_vec(),
            };
            return Ok(response(200, body));
        }
        assert_eq!(url.query(), Some("termCode=2025-2026-1"));
        match mode {
            CalendarResponse::Unauthorized => return Ok(response(401, Vec::new())),
            CalendarResponse::NetworkFailure => {
                return Err(ubaa_core::facade::UbaaError::new(
                    ErrorCode::NetworkError,
                    ubaa_core::facade::ErrorKind::Network,
                    true,
                    "合成校历网络故障",
                ));
            }
            CalendarResponse::ClearCache(cache) => {
                cache.clear().unwrap();
            }
            CalendarResponse::Ready => {}
            CalendarResponse::NoSelection
            | CalendarResponse::Ambiguous
            | CalendarResponse::Cancel(_) => {
                panic!("没有唯一选中的学期")
            }
        }
        let now = chrono::Utc::now();
        let fixture = include_str!("../../../../../fixtures/readonly/schedule-weeks.json")
            .replace(
                "2026-02-23",
                &(now - chrono::Duration::days(3))
                    .format("%Y-%m-%d")
                    .to_string(),
            )
            .replace(
                "2026-03-01",
                &(now + chrono::Duration::days(3))
                    .format("%Y-%m-%d")
                    .to_string(),
            );
        Ok(response(200, fixture.into_bytes()))
    }
}

fn seed_calendar(repository: &mut OfflineRepository, expired: bool) {
    let now = chrono::Utc::now() - chrono::Duration::days(if expired { 60 } else { 0 });
    for (query, payload) in [
        (
            CacheQuery::ScheduleTerms,
            CachePayload::Terms(vec![Term {
                item_code: "test-term".into(),
                selected: true,
                ..Default::default()
            }]),
        ),
        (
            CacheQuery::ScheduleWeeks {
                term: "test-term".into(),
            },
            CachePayload::Weeks(
                (0..5)
                    .map(|i| Week {
                        term: "test-term".into(),
                        serial_number: i + 1,
                        start_date: (now + chrono::Duration::days(i64::from(i) * 7 - 14))
                            .format("%Y-%m-%d 00:00:00")
                            .to_string(),
                        end_date: (now + chrono::Duration::days(i64::from(i) * 7 - 8))
                            .format("%Y-%m-%d 00:00:00")
                            .to_string(),
                        ..Default::default()
                    })
                    .collect(),
            ),
        ),
    ] {
        let ticket = repository
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query,
            })
            .unwrap();
        repository
            .publish(
                &ticket,
                payload,
                now.timestamp(),
                CacheCompleteness::Complete,
            )
            .unwrap();
    }
}

async fn run(
    client: &mut UbaaClient,
    cache: &OfflineCache,
    include_expired: bool,
) -> Vec<ubaa_core::facade::JudgeAssignmentSummary> {
    let mut plan = client
        .begin_judge_refresh(
            cache,
            JudgeRefreshOptions {
                include_expired,
                refresh_indices: true,
                detail_refresh: JudgeDetailRefresh::RefreshActive,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(plan.resolution().mode, ConnectionMode::Direct);
    loop {
        let result = client.next_judge_refresh(&mut plan).await.unwrap();
        assert_eq!(result.resolution.mode, ConnectionMode::Direct);
        assert_eq!(result.save_error, None);
        if result.batch.finished {
            assert!(result.batch.complete);
            return result.summaries;
        }
    }
}

fn calendar_requests(transport: &ScanTransport) -> Vec<&'static str> {
    transport
        .requests
        .lock()
        .unwrap()
        .iter()
        .filter_map(|request| {
            if request.url.contains("schoolCalendars.do") {
                Some("Terms")
            } else if request.url.contains("getTermWeeks.do") {
                Some("Weeks")
            } else {
                None
            }
        })
        .collect()
}

fn pause_calendar_request(
    transport: &ScanTransport,
    path: &'static str,
) -> Arc<tokio::sync::Notify> {
    let resume = Arc::new(tokio::sync::Notify::new());
    *transport.calendar_pause.lock().unwrap() = Some((path, resume.clone()));
    resume
}

async fn wait_for_paused_request<F: Future>(
    future: &mut Pin<Box<F>>,
    transport: &ScanTransport,
    expected: &[&str],
) {
    tokio::time::timeout(std::time::Duration::from_secs(2), async {
        loop {
            assert!(
                !std::future::poll_fn(|cx| Poll::Ready(future.as_mut().poll(cx).is_ready())).await,
                "future finished before pausing on expected calendar request {expected:?}"
            );
            if calendar_requests(transport) == expected {
                return;
            }
            tokio::time::sleep(std::time::Duration::from_millis(1)).await;
        }
    })
    .await
    .expect("timed out waiting for expected calendar request");
}

fn validation_count(transport: &ScanTransport) -> usize {
    transport
        .requests
        .lock()
        .unwrap()
        .iter()
        .filter(|request| request.url.contains("/serviceValidate?"))
        .count()
}

#[tokio::test]
async fn 静默校历遇到401仍降级并作废首页身份复用() {
    for (response, expected) in [
        (CalendarResponse::Ready, 1),
        (CalendarResponse::Unauthorized, 2),
    ] {
        let (root, mut client, cache, transport) = setup("judge-calendar-auth-expiry");
        client.begin_read_recovery_batch();
        client
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap();
        assert_eq!(validation_count(&transport), 1);
        *transport.calendar.lock().unwrap() = response;
        let mut worker = client.fork_parallel_readonly().unwrap();
        worker
            .begin_judge_refresh(&cache, JudgeRefreshOptions::default())
            .await
            .unwrap();
        assert_eq!(calendar_requests(&transport), ["Terms", "Weeks"]);
        assert_eq!(validation_count(&transport), 1);

        client
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap();
        assert_eq!(validation_count(&transport), expected);
        drop((client, cache));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 跨路校历核验遇到401仍降级并作废首页身份复用() {
    let (root, client, cache, transport) = setup("judge-calendar-cross-route-auth-expiry");
    drop(client);
    let store = FileSessionStore::new(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: 1000,
        last_activity: 1001,
    };
    store
        .save_dual(&DualSessionSnapshot::new(Some(slot.clone()), Some(slot)))
        .unwrap();
    let alternate = Arc::new(AtomicUsize::new(0));
    let mut client = UbaaClient::with_routing(
        transport.clone(),
        TaggedTransport {
            calls: alternate.clone(),
            status: 401,
        },
        store,
        RouteConfig::parse(
            "[route]\ndefault = \"direct\"\n[route.features]\nschedule = \"webvpn\"\n",
        )
        .unwrap(),
        NeverProbe,
    )
    .unwrap();
    client.begin_read_recovery_batch();
    client
        .begin_judge_refresh(&cache, JudgeRefreshOptions::default())
        .await
        .unwrap();
    assert_eq!(alternate.load(Ordering::SeqCst), 1);
    assert_eq!(calendar_requests(&transport), Vec::<String>::new());
    assert_eq!(validation_count(&transport), 1);

    client
        .recover_required_session(ReadonlyFeature::Judge)
        .await
        .unwrap();
    assert_eq!(validation_count(&transport), 2);
    drop((client, cache, transport));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 教务刷新教学周完成后希冀直接复用校历() {
    let (root, mut client, cache, transport) = setup("judge-calendar-academic");
    *transport.calendar.lock().unwrap() = CalendarResponse::Ready;
    client
        .refresh_cached_academic(&cache, AcademicQuery::Terms)
        .await
        .unwrap();
    transport.requests.lock().unwrap().clear();
    let mut judge_worker = client.fork_parallel_readonly().unwrap();
    let resume = pause_calendar_request(&transport, "getTermWeeks.do");
    let mut academic = Box::pin(client.refresh_cached_academic(
        &cache,
        AcademicQuery::Weeks {
            term: "2025-2026-1".into(),
        },
    ));
    wait_for_paused_request(&mut academic, &transport, &["Weeks"]).await;
    assert_eq!(calendar_requests(&transport), ["Weeks"]);

    let mut judge =
        Box::pin(judge_worker.begin_judge_refresh(&cache, JudgeRefreshOptions::default()));
    assert!(
        tokio::time::timeout(std::time::Duration::from_millis(30), &mut judge)
            .await
            .is_err(),
        "judge refresh must wait on in-flight academic calendar request"
    );
    assert_eq!(calendar_requests(&transport), ["Weeks"]);

    resume.notify_one();
    assert_eq!(academic.await.unwrap().save_error, None);
    judge.await.unwrap();
    assert_eq!(calendar_requests(&transport), ["Weeks"]);
    drop((client, judge_worker, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 导入学期与教学周的步骤等待同一校历刷新() {
    let (root, mut client, cache, transport) = setup("judge-calendar-import");
    *transport.calendar.lock().unwrap() = CalendarResponse::Ready;
    let mut academic_worker = client.fork_parallel_readonly().unwrap();
    let mut importer = client.fork_parallel_readonly().unwrap();
    let mut plan = importer
        .begin_schedule_import(&cache, "2025-2026-1")
        .await
        .unwrap();
    for (query, path, request) in [
        (AcademicQuery::Terms, "schoolCalendars.do", "Terms"),
        (
            AcademicQuery::Weeks {
                term: "2025-2026-1".into(),
            },
            "getTermWeeks.do",
            "Weeks",
        ),
    ] {
        transport.requests.lock().unwrap().clear();
        let resume = pause_calendar_request(&transport, path);
        let mut academic = Box::pin(academic_worker.refresh_cached_academic(&cache, query));
        wait_for_paused_request(&mut academic, &transport, &[request]).await;
        assert_eq!(calendar_requests(&transport), [request]);

        let mut import = Box::pin(importer.next_schedule_import(&mut plan));
        if let Ok(result) =
            tokio::time::timeout(std::time::Duration::from_millis(30), &mut import).await
        {
            result.unwrap();
            panic!("导入{request}步骤未等待进行中的教务请求");
        }
        assert_eq!(calendar_requests(&transport), [request]);

        resume.notify_one();
        assert_eq!(academic.await.unwrap().save_error, None);
        assert_eq!(import.await.unwrap().data.save_error, None);
        assert_eq!(calendar_requests(&transport), [request, request]);
    }
    drop((client, academic_worker, importer, plan, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 希冀补校历可在独立仓库竞争后保存教学周() {
    let (root, mut client, cache, transport) = setup("judge-calendar-shared-repository");
    *transport.calendar.lock().unwrap() = CalendarResponse::Ready;
    let mut other = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let resume = pause_calendar_request(&transport, "getTermWeeks.do");
    let mut judge = Box::pin(client.begin_judge_refresh(&cache, JudgeRefreshOptions::default()));
    wait_for_paused_request(&mut judge, &transport, &["Terms", "Weeks"]).await;
    assert_eq!(calendar_requests(&transport), ["Terms", "Weeks"]);

    let query = AcademicQuery::Weeks {
        term: "2025-2026-1".into(),
    };
    let pending = other
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: query.cache_query(),
        })
        .unwrap();
    resume.notify_one();
    judge.await.unwrap();
    assert_eq!(other.validate_read(&pending), Err(CacheError::Superseded));
    assert!(
        cache
            .read_academic(ConnectionMode::Direct, &query)
            .unwrap()
            .is_some()
    );
    assert_eq!(calendar_requests(&transport), ["Terms", "Weeks"]);
    drop((other, client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 索引附带的往期详情被筛除后仍按键交付预取结果() {
    let (root, mut client, cache, transport) = setup("judge-filtered-index-detail");
    transport.assignment_count.store(3, Ordering::SeqCst);
    transport.historical_details.store(true, Ordering::SeqCst);
    transport.semester_details.store(true, Ordering::SeqCst);
    run(&mut client, &cache, true).await;

    *transport.calendar.lock().unwrap() = CalendarResponse::Ready;
    transport.embedded_detail.store(true, Ordering::SeqCst);
    transport.historical_details.store(false, Ordering::SeqCst);
    transport.assignment_count.store(5, Ordering::SeqCst);
    let before = detail_request_count(&transport);
    let mut plan = client
        .begin_judge_refresh(
            &cache,
            JudgeRefreshOptions {
                refresh_indices: true,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let index = client.next_judge_refresh(&mut plan).await.unwrap();
    assert_eq!(index.batch.kind, JudgeScanKind::Assignments);
    assert_eq!(index.batch.course_id.as_deref(), Some("12"));
    assert_eq!(index.batch.assignments.len(), 3);
    let details = client.next_judge_refresh(&mut plan).await.unwrap();
    assert_eq!(detail_request_count(&transport) - before, 2);
    assert_eq!(details.save_error, None);
    for id in ["104", "105"] {
        assert!(
            details
                .summaries
                .iter()
                .any(|item| item.assignment_id == id)
        );
        assert!(
            cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), id.into())
                .unwrap()
                .is_some()
        );
    }

    drop((plan, client, cache));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 冷启动静默补齐校历后跳过已确认往期课() {
    let (root, mut client, cache, transport) = setup("judge-calendar-autofill");
    transport.historical_details.store(true, Ordering::SeqCst);
    run(&mut client, &cache, true).await;
    assert_eq!(calendar_requests(&transport), Vec::<&str>::new());
    assert!(
        cache
            .read_academic(ConnectionMode::Direct, &AcademicQuery::Terms)
            .unwrap()
            .is_none()
    );
    assert!(
        cache
            .read(
                &CacheScope {
                    route: ConnectionMode::Direct,
                    query: CacheQuery::JudgeCourseReview {
                        course_id: "12".into()
                    },
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_some()
    );
    transport.historical_details.store(false, Ordering::SeqCst);
    transport.semester_details.store(true, Ordering::SeqCst);
    *transport.calendar.lock().unwrap() = CalendarResponse::Ready;
    transport.requests.lock().unwrap().clear();

    assert_eq!(run(&mut client, &cache, false).await, Vec::new());
    assert_eq!(calendar_requests(&transport), ["Terms", "Weeks"]);
    assert!(
        cache
            .read_academic(
                ConnectionMode::Direct,
                &AcademicQuery::Weeks {
                    term: "2025-2026-1".into(),
                }
            )
            .unwrap()
            .is_some()
    );
    assert!(!transport.requests.lock().unwrap().iter().any(|request| {
        request.url.ends_with("courseID=12") || request.url.ends_with("courseID=13")
    }));
    assert_eq!(detail_request_count(&transport), 0);
    drop((client, cache, transport));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 校历补齐失败或选中学期不唯一时沿用本地兜底() {
    for (label, response, expected) in [
        (
            "network",
            CalendarResponse::NetworkFailure,
            &["Terms", "Weeks"][..],
        ),
        (
            "unauthorized",
            CalendarResponse::Unauthorized,
            &["Terms", "Weeks"][..],
        ),
        ("ambiguous", CalendarResponse::Ambiguous, &["Terms"][..]),
    ] {
        let (root, mut client, cache, transport) = setup(&format!("judge-calendar-{label}"));
        transport.semester_details.store(true, Ordering::SeqCst);
        run(&mut client, &cache, true).await;
        let when = chrono::Utc::now();
        let query = CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::JudgeDetail {
                course_id: "12".into(),
                assignment_id: "101".into(),
            },
        };
        let mut record = cache.read(&query, when.timestamp()).unwrap().unwrap();
        let CachePayload::JudgeDetail(detail) = &mut record.payload else {
            panic!()
        };
        detail.submission_status = JudgeSubmissionStatus::Unsubmitted;
        detail.start_time = Some(
            (when - chrono::Duration::days(60))
                .format("%Y-%m-%d %H:%M:%S")
                .to_string(),
        );
        detail.due_time = Some(
            (when - chrono::Duration::days(45))
                .format("%Y-%m-%d %H:%M:%S")
                .to_string(),
        );
        let mut repository = OfflineRepository::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            CacheKey::new([9; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let ticket = repository.begin_read(query).unwrap();
        repository
            .publish(
                &ticket,
                record.payload,
                when.timestamp(),
                CacheCompleteness::Complete,
            )
            .unwrap();
        *transport.calendar.lock().unwrap() = response;
        transport.requests.lock().unwrap().clear();

        let summaries = run(&mut client, &cache, false).await;
        assert_eq!(summaries.len(), 3, "{label}");
        assert_eq!(calendar_requests(&transport), expected, "{label}");
        let requests = transport.requests.lock().unwrap();
        assert!(
            !requests.iter().any(|r| r.url.ends_with("assignID=101")),
            "{label}"
        );
        assert!(
            requests.iter().any(|r| r.url.ends_with("assignID=102")),
            "{label}"
        );
        drop(requests);
        drop((repository, client, cache));
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 补校历期间清除缓存仍使希冀刷新失效() {
    let (root, mut client, cache, transport) = setup("judge-calendar-clear-cache");
    *transport.calendar.lock().unwrap() = CalendarResponse::ClearCache(cache.clone());
    let result = client
        .begin_judge_refresh(&cache, JudgeRefreshOptions::default())
        .await;
    assert!(matches!(
        result,
        Err(OfflineReadError::Cache(CacheError::Superseded))
    ));
    assert_eq!(calendar_requests(&transport), ["Terms", "Weeks"]);
    assert_eq!(detail_request_count(&transport), 0);
    drop((client, cache, transport));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 补校历期间取消后不读取教学周也不发布学期() {
    let (root, mut client, cache, transport) = setup("judge-calendar-cancel");
    let cancelled = Arc::new(std::sync::atomic::AtomicBool::new(false));
    *transport.calendar.lock().unwrap() = CalendarResponse::Cancel(cancelled.clone());
    let result = ubaa_core::facade::with_operation_control(
        move || {
            if cancelled.load(Ordering::SeqCst) {
                return Err(ubaa_core::facade::UbaaError::new(
                    ErrorCode::InvalidInput,
                    ubaa_core::facade::ErrorKind::Input,
                    false,
                    "合成取消信号",
                ));
            }
            Ok(())
        },
        client.begin_judge_refresh(&cache, JudgeRefreshOptions::default()),
    )
    .await;
    assert!(
        matches!(result, Err(OfflineReadError::Read(error)) if error.error.code == ErrorCode::InvalidInput)
    );
    assert_eq!(calendar_requests(&transport), ["Terms"]);
    assert!(
        cache
            .read_academic(ConnectionMode::Direct, &AcademicQuery::Terms)
            .unwrap()
            .is_none()
    );
    drop((client, cache, transport));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 本学期刷新跳过往期未提交课程且保留历史核验时间() {
    verify_scope(false, false);
}

#[test]
fn 混合课程先筛除往期作业且连续刷新不丢课程归属() {
    verify_scope(true, false);
}

fn verify_scope(mixed: bool, expired: bool) {
    let (root, mut client, cache, transport) = setup(&format!("judge-semester-{mixed}-{expired}"));
    transport.semester_details.store(true, Ordering::SeqCst);
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(async {
            run(&mut client, &cache, true).await;
            let mut repository = OfflineRepository::open(
                &root,
                "0123456789abcdef0123456789abcdef",
                CacheKey::new([9; 32]),
                CacheLimits::default(),
            )
            .unwrap();
            seed_calendar(&mut repository, expired);
            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::JudgeCourseReview {
                    course_id: "12".into(),
                },
            };
            let mut review = cache
                .read(&scope, chrono::Utc::now().timestamp())
                .unwrap()
                .unwrap();
            let CachePayload::JudgeCourseReview(metadata) = &mut review.payload else {
                panic!()
            };
            for item in &mut metadata.summaries {
                if !mixed || item.assignment_id == "101" {
                    item.start_time = Some("2000-01-01 00:00:00".into());
                    item.due_time = Some("2000-02-01 00:00:00".into());
                    item.submission_status = ubaa_core::facade::JudgeSubmissionStatus::Unsubmitted;
                }
            }
            let ticket = repository.begin_read(scope.clone()).unwrap();
            repository
                .publish(&ticket, review.payload, 100, CacheCompleteness::Complete)
                .unwrap();
            let historical = cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                .unwrap()
                .unwrap();
            for attempt in 0..3 {
                if !mixed && attempt == 2 {
                    let failed = repository.begin_read(scope.clone()).unwrap();
                    repository
                        .record_failure(&failed, chrono::Utc::now().timestamp())
                        .unwrap();
                }
                let before = transport.requests.lock().unwrap().len();
                let summaries = run(&mut client, &cache, false).await;
                let requests = transport.requests.lock().unwrap();
                assert!(
                    !requests[before..]
                        .iter()
                        .any(|r| r.url.ends_with("assignID=101")),
                    "往期详情不进入请求队列"
                );
                if !mixed {
                    assert!(
                        !requests[before..]
                            .iter()
                            .any(|r| r.url.ends_with("courseID=12")),
                        "往期课程不重新选课或读取索引"
                    );
                }
                assert_eq!(summaries.len(), if mixed { 2 } else { 1 });
                assert!(!summaries.iter().any(|s| s.assignment_id == "101"));
            }
            let unchanged = cache
                .read_judge_detail(ConnectionMode::Direct, "12".into(), "101".into())
                .unwrap()
                .unwrap();
            assert_eq!(unchanged.last_verified_at, historical.last_verified_at);
            let kept = cache
                .read(&scope, chrono::Utc::now().timestamp())
                .unwrap()
                .unwrap();
            let CachePayload::JudgeCourseReview(metadata) = kept.payload else {
                panic!()
            };
            assert_eq!(metadata.summaries.len(), 2, "缩小扫描后仍保留完整归属摘要");
            verify_explicit(&mut client, &cache, &mut repository, metadata.summaries).await;
            assert_eq!(
                run(&mut client, &cache, true).await.len(),
                3,
                "显式历史读取仍覆盖全部项目"
            );
        });
    drop((client, cache, transport));
    std::fs::remove_dir_all(root).unwrap();
}

impl ScanTransport {
    pub(super) fn semester_detail_body(&self) -> Vec<u8> {
        let body = include_str!("../../../../../fixtures/readonly/judge-detail.html");
        if !self.semester_details.load(Ordering::SeqCst) {
            return body.as_bytes().to_vec();
        }
        let now = chrono::Utc::now();
        body.replace(
            "2026-08-01",
            &(now - chrono::Duration::days(7))
                .format("%Y-%m-%d")
                .to_string(),
        )
        .replace(
            "2026-08-31",
            &(now + chrono::Duration::days(7))
                .format("%Y-%m-%d")
                .to_string(),
        )
        .into_bytes()
    }
}

#[test]
fn 校历跨期尚未更新时已确认往期课程仍不重新读取() {
    verify_scope(false, true);
}

async fn verify_explicit(
    client: &mut UbaaClient,
    cache: &OfflineCache,
    repository: &mut OfflineRepository,
    summaries: Vec<ubaa_core::facade::JudgeAssignmentSummary>,
) {
    // 模拟旧版默认摘要仍包含往期未提交作业，显式详情必须仍可打开。
    let legacy = repository
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::JudgeSummaries {
                include_expired: false,
            },
        })
        .unwrap();
    repository
        .publish(
            &legacy,
            CachePayload::JudgeSummaries(summaries),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let mut explicit = client
        .begin_judge_refresh(
            cache,
            JudgeRefreshOptions {
                current_assignment: Some(ubaa_core::facade::JudgeAssignmentKey {
                    course_id: "12".into(),
                    assignment_id: "101".into(),
                }),
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let index = client.next_judge_refresh(&mut explicit).await.unwrap();
    assert!(
        index
            .batch
            .assignments
            .iter()
            .any(|item| item.assignment_id == "101"),
        "显式历史详情必须保留索引目标"
    );
    let detail = client.next_judge_refresh(&mut explicit).await.unwrap();
    assert_eq!(detail.batch.detail.unwrap().assignment_id, "101");
    explicit.cancellation().cancel();
}
