use super::*;
use std::sync::Mutex;
use tokio::sync::Notify;

type WeekPause = (Arc<Notify>, Arc<Notify>);
use ubaa_core::facade::{
    CacheKey, CacheLimits, CachePayload, CacheQuery, CacheScope, CoreEvent, OfflineCache,
};

#[derive(Clone, Default)]
struct ImportTransport {
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    fail_second: Arc<std::sync::atomic::AtomicBool>,
    two_terms: Arc<std::sync::atomic::AtomicBool>,
    weeks_today: Arc<std::sync::atomic::AtomicBool>,
    unknown_weeks: Arc<std::sync::atomic::AtomicBool>,
    unknown_week: Arc<std::sync::atomic::AtomicBool>,
    pause_last_week: Arc<Mutex<Option<WeekPause>>>,
}
impl ImportTransport {
    fn apply_current_weeks(&self, body: &mut Vec<u8>) {
        if self.weeks_today.load(Ordering::SeqCst) {
            let today = chrono::Utc::now()
                .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).unwrap())
                .date_naive();
            let mut value: serde_json::Value = serde_json::from_slice(body).unwrap();
            for (index, week) in value["datas"]
                .as_array_mut()
                .unwrap()
                .iter_mut()
                .enumerate()
            {
                let start = today + chrono::Days::new(u64::try_from(index).unwrap() * 7);
                week["startDate"] = serde_json::json!(start.to_string());
                week["endDate"] = serde_json::json!((start + chrono::Days::new(6)).to_string());
            }
            *body = serde_json::to_vec(&value).unwrap();
        }
    }

    async fn wait_if_paused(&self) {
        let pause = self.pause_last_week.lock().unwrap().take();
        if let Some((entered, release)) = pause {
            entered.notify_one();
            release.notified().await;
        }
    }
}
#[async_trait]
impl HttpTransport for ImportTransport {
    async fn execute(&self, mut request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let actual_url = request.url.clone();
        if let Ok(direct) = ubaa_core::facade::testing::from_webvpn_url(&actual_url) {
            request.url = direct;
        }

        if request.url.contains("/personal/frontend/data/info") {
            return Ok(HttpResponse::new(
                200,
                actual_url,
                r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                    .as_bytes()
                    .to_vec(),
            ));
        }
        self.requests.lock().unwrap().push(request.clone());
        if request.url.contains("/gsapp/sys/wdkbapp/") {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                503,
                request.url,
                Vec::new(),
            ));
        }
        let mut body = if request.url.contains("/serviceValidate?") {
            include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec()
        } else if request.url.contains("currentUser.do") {
            br#"{"code":"0","datas":{"userId":"synthetic-user"}}"#.to_vec()
        } else if request.url.contains("schoolCalendars.do") {
            include_bytes!("../../../../../fixtures/readonly/schedule-terms.json").to_vec()
        } else if request.url.contains("getTermWeeks.do") {
            br#"{"code":"0","datas":[{"startDate":"2026-02-23","endDate":"2026-03-01","term":"2025-2026-1","curWeek":true,"serialNumber":1,"name":"Week 1"},{"startDate":"2026-03-02","endDate":"2026-03-08","term":"2025-2026-1","curWeek":false,"serialNumber":2,"name":"Week 2"}]}"#.to_vec()
        } else if request.url.contains("getMyScheduleDetail.do") {
            let body = String::from_utf8_lossy(&request.body);
            if body.contains("week=2") && self.fail_second.load(Ordering::SeqCst) {
                return Err(ubaa_core::facade::UbaaError::new(
                    ErrorCode::NetworkError,
                    ubaa_core::facade::ErrorKind::Network,
                    true,
                    "合成第二周失败",
                ));
            }
            if body.contains("week=2") {
                self.wait_if_paused().await;
            }
            include_bytes!("../../../../../fixtures/readonly/schedule-week.json").to_vec()
        } else {
            panic!("未预期的合成只读请求");
        };
        if request.url.contains("getTermWeeks.do") {
            self.apply_current_weeks(&mut body);
        }
        if self.two_terms.load(Ordering::SeqCst) {
            if request.url.contains("schoolCalendars.do") {
                let mut value: serde_json::Value = serde_json::from_slice(&body).unwrap();
                value["datas"].as_array_mut().unwrap().push(serde_json::json!({"itemCode":"2025-2026-2","itemName":"Other fixture term","selected":false,"itemIndex":2}));
                body = serde_json::to_vec(&value).unwrap();
            } else if request.url.contains("getTermWeeks.do") {
                let url = url::Url::parse(&request.url).unwrap();
                let term = url
                    .query_pairs()
                    .find(|(key, _)| key == "termCode")
                    .unwrap()
                    .1
                    .to_string();
                let mut value: serde_json::Value = serde_json::from_slice(&body).unwrap();
                for week in value["datas"].as_array_mut().unwrap() {
                    week["term"] = serde_json::json!(term);
                }
                body = serde_json::to_vec(&value).unwrap();
            }
        }
        let weekly = request.url.contains("getMyScheduleDetail.do");
        if (weekly && self.unknown_week.load(Ordering::SeqCst))
            || (request.url.contains("getTermWeeks.do")
                && self.unknown_weeks.load(Ordering::SeqCst))
        {
            let mut value: serde_json::Value = serde_json::from_slice(&body).unwrap();
            value["code"] = serde_json::json!("unconfirmed");
            body = serde_json::to_vec(&value).unwrap();
        }
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200, actual_url, body,
        ))
    }
}
fn setup(
    root: &std::path::Path,
    mode: ConnectionMode,
    transport: ImportTransport,
) -> (UbaaClient, OfflineCache) {
    let store = FileSessionStore::new(root).unwrap();
    store
        .save(&SessionSnapshot {
            mode,
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let mode = if mode == ConnectionMode::Direct {
        "direct"
    } else {
        "webvpn"
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        transport,
        store,
        RouteConfig::parse(&format!("[route]\ndefault=\"{mode}\"\n")).unwrap(),
        NeverProbe,
    )
    .unwrap();
    let cache = OfflineCache::open(
        root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    (client, cache)
}
fn imported(mode: ConnectionMode) -> CacheScope {
    CacheScope {
        route: mode,
        query: CacheQuery::ImportedSchedules,
    }
}

#[tokio::test]
async fn 缺少账号仓库时优先报告缺会话且不发送请求() {
    for (mode, policy) in [
        (ConnectionMode::Direct, "direct"),
        (ConnectionMode::WebVpn, "webvpn"),
    ] {
        let root = crate::test_tmp::test_temp_dir("schedule-import-without-cache").unwrap();
        for (signed_in, expected) in [
            (false, ErrorCode::AuthenticationRequired),
            (true, ErrorCode::InternalError),
        ] {
            let store = FileSessionStore::new(&root).unwrap();
            if signed_in {
                store
                    .save(&SessionSnapshot {
                        mode,
                        cookies: Vec::new(),
                        authenticated_at: 1000,
                        last_activity: 1001,
                    })
                    .unwrap();
            }
            let requests = Arc::new(AtomicUsize::new(0));
            let config = RouteConfig::parse(&format!("[route]\ndefault=\"{policy}\"\n")).unwrap();
            let client = UbaaClient::with_routing(
                CountingTransport(Arc::clone(&requests)),
                CountingTransport(Arc::clone(&requests)),
                store,
                config,
                NeverProbe,
            )
            .unwrap();
            let error = client
                .scan_schedule_import("2025-2026-1")
                .await
                .unwrap_err();
            assert_eq!(error.error.code, expected, "{mode:?}, {signed_in}");
            assert_eq!(requests.load(Ordering::SeqCst), 0);
        }
    }
}

#[test]
fn 两路线逐元数据和单周返回_全部完成后才发布() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let root = test_root("schedule-import");
        let transport = ImportTransport::default();
        let (client, cache) = setup(&root, mode, transport.clone());
        runtime.block_on(async {
            let mut events = client.subscribe_events();
            let result = client.scan_schedule_import("2025-2026-1").await.unwrap();
            assert_eq!(result.resolution.mode, mode);
            assert_eq!(result.data.schedules.len(), 2);
            assert!(cache.read(&imported(mode), 1).unwrap().is_some());
            assert!(
                cache
                    .read(
                        &CacheScope {
                            route: mode,
                            query: CacheQuery::ScheduleImport {
                                term: "2025-2026-1".into()
                            },
                        },
                        1
                    )
                    .unwrap()
                    .is_none()
            );
            assert_eq!(
                next_import_event(&mut events),
                (false, "2025-2026-1".into())
            );
            assert_eq!(next_import_event(&mut events), (true, "2025-2026-1".into()));
        });
        let requests = transport.requests.lock().unwrap();
        let weeks: Vec<_> = requests
            .iter()
            .filter(|request| request.url.contains("getMyScheduleDetail.do"))
            .collect();
        assert_eq!(weeks.len(), 2);
        for request in weeks {
            assert_eq!(request.method, ubaa_core::facade::testing::HttpMethod::Post);
            let fields: std::collections::HashMap<_, _> =
                url::form_urlencoded::parse(&request.body).collect();
            assert_eq!(fields.len(), 3);
            assert_eq!(fields["type"], "week");
            assert_eq!(fields["termCode"], "2025-2026-1");
        }
        drop(requests);
        drop((client, cache));
        let _ = std::fs::remove_dir_all(root);
    }
}
#[test]
fn 部分周失败保留此前完整导入且不自动重发() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let root = test_root("schedule-import-partial");
    let transport = ImportTransport::default();
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport.clone());
    runtime.block_on(async {
        client.scan_schedule_import("2025-2026-1").await.unwrap();
        let before=cache.read(&imported(ConnectionMode::Direct),1).unwrap().unwrap();
        assert!(matches!(&before.payload,CachePayload::ImportedSchedules(values) if values[0].schedules.len()==2));
        transport.fail_second.store(true,Ordering::SeqCst);
        let mut events = client.subscribe_events();
        let before_calls = transport.requests.lock().unwrap().iter().filter(|r| r.url.contains("getMyScheduleDetail.do")).count();
        assert!(client.scan_schedule_import("2025-2026-1").await.is_err());
        let after_calls = transport.requests.lock().unwrap().iter().filter(|r| r.url.contains("getMyScheduleDetail.do")).count();
        assert_eq!(after_calls - before_calls, 2);
        assert_no_import_events(&mut events);
        let after=cache.read(&imported(ConnectionMode::Direct),1).unwrap().unwrap();
        assert_eq!(before.payload,after.payload);assert_eq!(before.fetched_at,after.fetched_at);
    });
    drop((client, cache));
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 未获证实的包装码不进入完整导入_普通接口容错保持() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    for weeks in [false, true] {
        let root = test_root("schedule-import-unknown");
        let transport = ImportTransport::default();
        let (client, cache) = setup(&root, ConnectionMode::Direct, transport.clone());
        runtime.block_on(async {
            if weeks {
                transport.unknown_weeks.store(true, Ordering::SeqCst);
                assert!(client.schedule_weeks("2025-2026-1").await.is_ok());
            } else {
                transport.unknown_week.store(true, Ordering::SeqCst);
                assert!(client.schedule_week("2025-2026-1", 1).await.is_ok());
            }
            assert!(client.scan_schedule_import("2025-2026-1").await.is_err());
            assert!(
                cache
                    .read(&imported(ConnectionMode::Direct), 1)
                    .unwrap()
                    .is_none()
            );
        });
        drop((client, cache));
        let _ = std::fs::remove_dir_all(root);
    }
}
#[test]
fn facade精确读取已导入的周次与日期_不发送网络() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let root = test_root("schedule-import-local");
    let transport = ImportTransport::default();
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport.clone());
    runtime.block_on(async {
        client.scan_schedule_import("2025-2026-1").await.unwrap();
    });
    let before = transport.requests.lock().unwrap().len();
    let query = CacheQuery::ScheduleToday {
        date: "2026-02-23".into(),
    };
    let value = cache
        .read_imported_schedule(ConnectionMode::Direct, query)
        .unwrap()
        .unwrap();
    assert!(matches!(value.payload,CachePayload::Today(items) if items.len()==1));
    assert!(
        cache
            .read_imported_schedule(
                ConnectionMode::WebVpn,
                CacheQuery::ScheduleWeek {
                    term: "2025-2026-1".into(),
                    week: 1
                }
            )
            .unwrap()
            .is_some()
    );
    let value = cache
        .read_academic(
            ConnectionMode::Direct,
            &ubaa_core::facade::AcademicQuery::Week {
                term: "2025-2026-1".into(),
                week: 2,
            },
        )
        .unwrap()
        .unwrap();
    assert!(matches!(value.payload, CachePayload::Week(_)));
    assert_eq!(transport.requests.lock().unwrap().len(), before);
    drop((client, cache));
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 不同学期导入互不替代_交错完成后均保留() {
    let root = test_root("schedule-import-interleaved");
    let transport = ImportTransport::default();
    transport.two_terms.store(true, Ordering::SeqCst);
    let pause = pause_second_week(&transport);
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport);
    let other_state = ImportTransport::default();
    other_state.two_terms.store(true, Ordering::SeqCst);
    let other_root = test_root("schedule-import-interleaved-other");
    let (other, _) = setup(&other_root, ConnectionMode::Direct, other_state);
    let same_cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    other.bind_offline_cache(&same_cache).unwrap();
    let mut events = client.subscribe_events();
    let scan = tokio::spawn(async move { client.scan_schedule_import("2025-2026-1").await });
    wait_for_week(&pause.0).await;
    assert!(
        matches!(events.try_recv(), Some(CoreEvent::ScheduleImportProgress {
        term, completed_weeks: 0, total_weeks: 2
    }) if term == "2025-2026-1")
    );
    assert!(
        matches!(events.try_recv(), Some(CoreEvent::ScheduleImportProgress {
        term, completed_weeks: 1, total_weeks: 2
    }) if term == "2025-2026-1")
    );
    assert_eq!(
        next_import_event(&mut events),
        (false, "2025-2026-1".into())
    );
    let stage = cache
        .read(
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::ScheduleImport {
                    term: "2025-2026-1".into(),
                },
            },
            1,
        )
        .unwrap()
        .unwrap();
    assert_eq!(
        stage.completeness,
        ubaa_core::facade::CacheCompleteness::Partial
    );
    assert!(
        matches!(stage.payload, CachePayload::ImportedSchedules(values) if values[0].schedules.len() == 1)
    );
    assert_eq!(other.cache_usage().unwrap().entry_count, 0);
    assert!(
        cache
            .read(&imported(ConnectionMode::Direct), 1)
            .unwrap()
            .is_none()
    );
    other.scan_schedule_import("2025-2026-2").await.unwrap();
    pause.1.notify_one();
    scan.await.unwrap().unwrap();
    assert_eq!(next_import_event(&mut events), (true, "2025-2026-1".into()));
    let saved = cache
        .read(&imported(ConnectionMode::Direct), 1)
        .unwrap()
        .unwrap();
    let CachePayload::ImportedSchedules(values) = saved.payload else {
        panic!("应保存完整导入")
    };
    assert_eq!(other.cache_usage().unwrap().entry_count, 0);
    assert_eq!(values.len(), 2);
    for term in ["2025-2026-1", "2025-2026-2"] {
        assert!(
            values
                .iter()
                .any(|value| value.term_code == term && value.schedules.len() == 2)
        );
    }
}

#[tokio::test]
async fn 清理缓存后进行中的学期导入不再写回或广播() {
    let root = test_root("schedule-import-superseded");
    let transport = ImportTransport::default();
    let pause = pause_second_week(&transport);
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport);
    let mut events = client.subscribe_events();
    let scan = tokio::spawn(async move { client.scan_schedule_import("2025-2026-1").await });
    wait_for_week(&pause.0).await;
    assert_eq!(
        next_import_event(&mut events),
        (false, "2025-2026-1".into())
    );
    cache.clear().unwrap();
    pause.1.notify_one();
    assert!(scan.await.unwrap().is_err());
    assert_no_import_events(&mut events);
    assert!(
        cache
            .read(&imported(ConnectionMode::Direct), 1)
            .unwrap()
            .is_none()
    );
}

fn pause_second_week(transport: &ImportTransport) -> WeekPause {
    let pause = (Arc::new(Notify::new()), Arc::new(Notify::new()));
    *transport.pause_last_week.lock().unwrap() = Some(pause.clone());
    pause
}

async fn wait_for_week(entered: &Notify) {
    tokio::time::timeout(std::time::Duration::from_secs(30), entered.notified())
        .await
        .unwrap();
}

fn next_import_event(events: &mut ubaa_core::facade::CoreEventReceiver) -> (bool, String) {
    while let Some(event) = events.try_recv() {
        if let CoreEvent::ResourceUpdated {
            resource,
            scope_key: Some(term),
            batch_final,
            ..
        } = event
        {
            assert_eq!(resource, "schedule_import");
            return (batch_final, term);
        }
    }
    panic!("缺少课表导入更新事件");
}

fn assert_no_import_events(events: &mut ubaa_core::facade::CoreEventReceiver) {
    while let Some(event) = events.try_recv() {
        assert!(!matches!(event, CoreEvent::ResourceUpdated { .. }));
    }
}

#[test]
fn 完整导入收尾不遮蔽后来完成的精确周查询_时钟回退也保留() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let root = test_root("schedule-import-later-week");
    let transport = ImportTransport::default();
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport.clone());
    runtime.block_on(async {
        let pause = pause_second_week(&transport);
        let client = Arc::new(client);
        let scan_client = client.clone();
        let scan =
            tokio::spawn(async move { scan_client.scan_schedule_import("2025-2026-1").await });
        wait_for_week(&pause.0).await;
        // 同一精确周范围的较新成功观察，取得时系统时钟发生回退。
        let mut repo = ubaa_core::facade::OfflineRepository::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            CacheKey::new([9; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let query = CacheQuery::ScheduleWeek {
            term: "2025-2026-1".into(),
            week: 1,
        };
        let ticket = repo
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query,
            })
            .unwrap();
        let _ = repo
            .publish(
                &ticket,
                CachePayload::Week(ubaa_core::facade::WeeklySchedule {
                    name: "后来单周结果".into(),
                    ..Default::default()
                }),
                100,
                ubaa_core::facade::CacheCompleteness::Complete,
            )
            .unwrap();
        pause.1.notify_one();
        scan.await.unwrap().unwrap();
        let read = cache
            .read_academic(
                ConnectionMode::Direct,
                &ubaa_core::facade::AcademicQuery::Week {
                    term: "2025-2026-1".into(),
                    week: 1,
                },
            )
            .unwrap()
            .unwrap();
        assert!(matches!(read.payload,CachePayload::Week(week) if week.name=="后来单周结果"));
    });
    drop(cache);
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 今日精确快照缺失时仅从已覆盖的完整导入恢复() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let root = test_root("schedule-import-today");
    let transport = ImportTransport::default();
    transport.weeks_today.store(true, Ordering::SeqCst);
    let (client, cache) = setup(&root, ConnectionMode::Direct, transport.clone());
    runtime.block_on(async {
        client.scan_schedule_import("2025-2026-1").await.unwrap();
    });
    let before = transport.requests.lock().unwrap().len();
    assert!(cache.read_today(ConnectionMode::Direct).unwrap().is_some());
    assert!(cache.read_today(ConnectionMode::WebVpn).unwrap().is_some());
    assert_eq!(transport.requests.lock().unwrap().len(), before);
    drop((client, cache));
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 完整导入可恢复学期索引_保留原取得修订且较新普通索引优先() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let root = test_root("import-term-index");
    let (client, cache) = setup(&root, ConnectionMode::Direct, ImportTransport::default());
    let mut repo = ubaa_core::facade::OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    runtime.block_on(async {
        assert!(cache.read_academic(ConnectionMode::Direct, &ubaa_core::facade::AcademicQuery::Terms).unwrap().is_none());
        client.scan_schedule_import("2025-2026-1").await.unwrap();
        let terms = cache.read_academic(ConnectionMode::Direct, &ubaa_core::facade::AcademicQuery::Terms).unwrap().expect("完整导入需提供索引退路");
        assert!(matches!(&terms.payload, CachePayload::Terms(items) if items.iter().any(|term| term.item_code == "2025-2026-1")));
        let ordinary = repo.begin_read(CacheScope { route: ConnectionMode::Direct, query: CacheQuery::ScheduleTerms }).unwrap();
        let _ = repo.publish(&ordinary, CachePayload::Terms(vec![ubaa_core::facade::Term { item_code: "newer".into(), ..Default::default() }]), 1, ubaa_core::facade::CacheCompleteness::Complete).unwrap();
        let newer = cache.read_academic(ConnectionMode::Direct, &ubaa_core::facade::AcademicQuery::Terms).unwrap().unwrap();
        assert_eq!(newer.fetched_at, 1);
        assert!(matches!(newer.payload, CachePayload::Terms(items) if items[0].item_code == "newer"));
    });
    drop((client, cache, repo));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 普通教学周缓存跨周重算当前周_未知日期和错学期不沿用旧标记() {
    use ubaa_core::facade::{AcademicQuery, CacheCompleteness, OfflineRepository, Week};
    let root = test_root("ordinary-week-current");
    let (_, cache) = setup(&root, ConnectionMode::Direct, ImportTransport::default());
    let mut repo = OfflineRepository::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let today = chrono::Utc::now()
        .with_timezone(&chrono::FixedOffset::east_opt(8 * 3600).unwrap())
        .date_naive();
    let past = today - chrono::Days::new(7);
    let weeks = vec![
        Week {
            term: "term".into(),
            serial_number: 1,
            start_date: past.to_string(),
            end_date: past.to_string(),
            cur_week: true,
            ..Default::default()
        },
        Week {
            term: "term".into(),
            serial_number: 2,
            start_date: format!("{today} 00:00:00"),
            end_date: today.to_string(),
            cur_week: false,
            ..Default::default()
        },
        Week {
            term: "term".into(),
            serial_number: 3,
            start_date: "unknown".into(),
            cur_week: true,
            ..Default::default()
        },
        Week {
            term: "other".into(),
            serial_number: 4,
            start_date: today.to_string(),
            end_date: today.to_string(),
            cur_week: true,
            ..Default::default()
        },
    ];
    let ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: CacheQuery::ScheduleWeeks {
                term: "term".into(),
            },
        })
        .unwrap();
    let _ = repo
        .publish(
            &ticket,
            CachePayload::Weeks(weeks),
            100,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let value = cache
        .read_academic(
            ConnectionMode::Direct,
            &AcademicQuery::Weeks {
                term: "term".into(),
            },
        )
        .unwrap()
        .unwrap();
    assert_eq!(value.fetched_at, 100);
    let CachePayload::Weeks(weeks) = value.payload else {
        panic!("需要周次")
    };
    assert_eq!(
        weeks
            .iter()
            .filter(|week| week.cur_week)
            .map(|week| week.serial_number)
            .collect::<Vec<_>>(),
        [2]
    );
    drop((repo, cache));
    std::fs::remove_dir_all(root).unwrap();
}
