use super::*;
use ubaa_core::facade::{
    CacheCompleteness, CacheError, CacheKey, CacheLimits, CachePayload, CachePublication,
    CacheScope, LibBookCacheQuery, LibBookReadData, OfflineCache,
};
#[derive(Clone)]
struct CacheTransport {
    mode: Arc<AtomicUsize>,
    calls: Arc<AtomicUsize>,
}
#[async_trait]
impl HttpTransport for CacheTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.calls.fetch_add(1, Ordering::SeqCst);
        let path = url::Url::parse(&request.url).unwrap().path().to_owned();
        if path == "/serviceValidate" {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                request.url,
                include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec(),
            ));
        }
        if path == "/login" {
            let mut response =
                ubaa_core::facade::testing::sso_fixture_response(302, request.url, Vec::new());
            response.headers.insert(
                "Location".into(),
                vec!["https://booking.lib.buaa.edu.cn/v4/login/cas?cas=synthetic".into()],
            );
            return Ok(response);
        }
        if path == "/v4/login/user" {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                request.url,
                br#"{"code":0,"data":{"member":{"token":"synthetic"}}}"#.to_vec(),
            ));
        }
        let mode = self.mode.load(Ordering::SeqCst);
        assert_eq!(
            request.headers.get("Authorization").map(String::as_str),
            Some("bearersynthetic")
        );
        let input: serde_json::Value = serde_json::from_slice(&request.body).unwrap();
        let body = match path.as_str() {
            _ if mode == 4 => r#"{"code":1,"data":{}}"#,
            _ if mode == 6 => r#"{"code":1,"data":{"list":{}}}"#,
            _ if mode == 7 => r#"{"code":1,"data":[]}"#,
            "/v4/space/pcTopFor" => {
                assert_eq!(input["day"], "2026-09-22");
                r#"{"code":1,"data":{"list":[{"id":"p1","name":"合成楼馆"}]}}"#
            }
            "/v4/space/pick" => {
                assert_eq!(input["premisesIds"], "p1");
                assert_eq!(input["storeyIds"], serde_json::json!(["f1"]));
                r#"{"code":1,"data":{"area":[{"id":"a1","name":"合成分区"}]}}"#
            }
            "/v4/Space/map" if mode == 5 => {
                r#"{"code":1,"data":{"area":{"id":"a1"},"date":{"list":[{"day":"2026-10-02","book_start":"00:00","book_end":"23:59","book_close":"23:59","times":[{"id":"m1","start":"08:00","end":"09:00"}]},{"day":"2026-10-03","book_start":"00:00","book_end":"23:59","book_close":"23:59","times":[{"id":"m2","start":"14:00","end":"15:00"}]}]}}}"#
            }
            "/v4/Space/map" => r#"{"code":1,"data":{"area":{"id":"a1"},"date":{"list":[]}}}"#,
            "/v4/Space/seat" => {
                assert_eq!(input["id"], "a1");
                assert_eq!(input["start_time"], "08:00");
                assert_eq!(input["end_time"], "09:00");
                r#"{"code":1,"data":{"list":[{"id":"s1","status":"1","name":"合成座位"}]}}"#
            }
            "/v4/member/seat" => match mode {
                2 => r#"{"code":1,"data":{"data":[],"current_page":2,"per_page":20}}"#,
                3 => r#"{"code":1,"data":{"data":[],"current_page":1,"per_page":20}}"#,
                8 => r#"{"code":1,"data":{"data":[],"current_page":2}}"#,
                9 => r#"{"code":1,"data":{"data":[],"per_page":10}}"#,
                _ => {
                    r#"{"code":1,"data":{"data":[{"id":"b1","status":"1"}],"current_page":1,"per_page":20}}"#
                }
            },
            _ => panic!("出现未授权的合成请求"),
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            if mode == 1 { 503 } else { 200 },
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}
fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, CacheTransport) {
    let store = FileSessionStore::new(root).unwrap();
    store
        .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let transport = CacheTransport {
        mode: Arc::new(AtomicUsize::new(0)),
        calls: Arc::new(AtomicUsize::new(0)),
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        NeverProbe,
    )
    .unwrap();
    let cache = OfflineCache::open(
        root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (client, cache, transport)
}

#[test]
fn 图书馆五范围失败保留错页拒绝且合法空页替换() {
    let root = test_root("libbook-cache");
    let (mut client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    for query in [
        LibBookCacheQuery::Libraries {
            day: "2026-09-22".into(),
        },
        LibBookCacheQuery::Areas {
            premises_id: "p1".into(),
            storey_id: Some("f1".into()),
            day: "2026-09-22".into(),
        },
        LibBookCacheQuery::AreaDetail {
            area_id: "a1".into(),
        },
        LibBookCacheQuery::Seats {
            area_id: "a1".into(),
            day: "2026-09-22".into(),
            start_time: "08:00".into(),
            end_time: "09:00".into(),
        },
        LibBookCacheQuery::Bookings { page: 1, limit: 20 },
    ] {
        let online = runtime
            .block_on(client.refresh_cached_libbook(&cache, query.clone()))
            .unwrap();
        assert!(online.complete);
        assert!(online.result.save_error.is_none());
        let old = cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (query).cache_query(),
                },
                chrono::Utc::now().timestamp(),
            )
            .unwrap()
            .unwrap();
        assert!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::WebVpn,
                        query: (query).cache_query()
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .is_some()
        );
        transport.mode.store(1, Ordering::SeqCst);
        assert!(
            runtime
                .block_on(client.refresh_cached_libbook(&cache, query.clone()))
                .is_err()
        );
        assert_eq!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: (query).cache_query()
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .unwrap()
                .payload,
            old.payload
        );
        transport.mode.store(4, Ordering::SeqCst);
        let partial = runtime
            .block_on(client.refresh_cached_libbook(&cache, query.clone()))
            .unwrap();
        assert!(!partial.complete);
        assert_eq!(
            cache
                .read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: (query).cache_query()
                    },
                    chrono::Utc::now().timestamp()
                )
                .unwrap()
                .unwrap()
                .payload,
            old.payload
        );
        transport.mode.store(0, Ordering::SeqCst);
    }
    check_bookings(&mut client, &cache, &transport, &runtime);
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

fn check_bookings(
    client: &mut UbaaClient,
    cache: &OfflineCache,
    transport: &CacheTransport,
    runtime: &tokio::runtime::Runtime,
) {
    let query = LibBookCacheQuery::Bookings { page: 1, limit: 20 };
    transport.mode.store(2, Ordering::SeqCst);
    let wrong = runtime
        .block_on(client.refresh_cached_libbook(cache, query.clone()))
        .unwrap();
    assert!(!wrong.complete);
    assert_eq!(wrong.result.save_error, Some(CacheError::InvalidInput));
    let CachePayload::LibBookBookings(saved) = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (query).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("载荷类型错误")
    };
    assert_eq!(saved.bookings.len(), 1);
    transport.mode.store(3, Ordering::SeqCst);
    assert!(
        runtime
            .block_on(client.refresh_cached_libbook(cache, query.clone()))
            .unwrap()
            .complete
    );
    let CachePayload::LibBookBookings(saved) = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (query).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("载荷类型错误")
    };
    assert_eq!(
        saved.bookings,
        [] as [ubaa_core::facade::CachedLibBookBooking; 0]
    );
    let calls = transport.calls.load(Ordering::SeqCst);
    assert!(
        runtime
            .block_on(
                client.refresh_cached_libbook(
                    cache,
                    LibBookCacheQuery::Bookings { page: 0, limit: 20 }
                )
            )
            .is_err()
    );
    assert_eq!(transport.calls.load(Ordering::SeqCst), calls);
}

#[test]
fn 图书馆缓存重读保留逐日时段且旧详情不扩张序列化() {
    let root = test_root("libbook-schedule-cache");
    let (client, cache, transport) = setup(&root);
    transport.mode.store(5, Ordering::SeqCst);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let query = LibBookCacheQuery::AreaDetail {
        area_id: "a1".into(),
    };
    let fresh = runtime
        .block_on(client.refresh_cached_libbook(&cache, query.clone()))
        .unwrap();
    assert!(fresh.result.save_error.is_none());
    let CachePayload::LibBookAreaDetail(detail) = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (query).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("应是同分区日程");
    };
    let schedule = detail.schedule.unwrap();
    assert_eq!(schedule.days.len(), 2);
    assert_eq!(schedule.days[0].day, "2026-10-02");
    assert_eq!(schedule.days[0].time_slots[0].start, "08:00");
    assert_eq!(schedule.days[1].day, "2026-10-03");
    assert_eq!(schedule.days[1].time_slots[0].start, "14:00");
    let legacy = runtime.block_on(client.libbook_area_detail("a1")).unwrap();
    assert!(
        !serde_json::to_string(&legacy.data)
            .unwrap()
            .contains("schedule")
    );
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 图书馆楼馆分区座位区分在线离线部分和合法空结果() {
    let root = test_root("libbook-list-completeness");
    let (client, cache, transport) = setup(&root);
    for (query, id, expected_empty) in [
        (
            LibBookCacheQuery::Libraries {
                day: "2026-09-22".into(),
            },
            "p1",
            CachePayload::LibBookLibraries(vec![]),
        ),
        (
            LibBookCacheQuery::Areas {
                premises_id: "p1".into(),
                storey_id: Some("f1".into()),
                day: "2026-09-22".into(),
            },
            "a1",
            CachePayload::LibBookAreas(vec![]),
        ),
        (
            LibBookCacheQuery::Seats {
                area_id: "a1".into(),
                day: "2026-09-22".into(),
                start_time: "08:00".into(),
                end_time: "09:00".into(),
            },
            "s1",
            CachePayload::LibBookSeats(vec![]),
        ),
    ] {
        let route = ConnectionMode::Direct;
        let scope = CacheScope {
            route,
            query: query.cache_query(),
        };
        let now = chrono::Utc::now().timestamp();
        let read = || cache.read(&scope, now).unwrap().unwrap();
        transport.mode.store(0, Ordering::SeqCst);
        let online = client
            .refresh_cached_libbook(&cache, query.clone())
            .await
            .unwrap();
        let old = read();
        assert!(online.complete);
        assert_eq!(online.publication, Some(CachePublication::Stored));
        assert_eq!(online.online_routes, [route]);
        assert_eq!(online.result.scope, scope);
        assert_eq!(old.scope, scope);
        assert_eq!(old.fetched_at, online.result.fetched_at);
        let online_ids: Vec<&str> = match &online.result.data {
            LibBookReadData::Libraries(rows) => rows.iter().map(|row| row.id.as_str()).collect(),
            LibBookReadData::Areas(rows) => rows.iter().map(|row| row.id.as_str()).collect(),
            LibBookReadData::Seats(rows) => rows.iter().map(|row| row.id.as_str()).collect(),
            LibBookReadData::AreaDetail(_) | LibBookReadData::Bookings(_) => {
                panic!("应读取三个列表入口之一")
            }
        };
        assert_eq!(online_ids, [id]);
        assert_eq!(old.completeness, CacheCompleteness::Complete);

        transport.mode.store(1, Ordering::SeqCst);
        assert!(
            client
                .refresh_cached_libbook(&cache, query.clone())
                .await
                .is_err()
        );
        let offline = read();
        assert_eq!(offline.scope, scope);
        assert_eq!(offline.payload, old.payload);
        assert_eq!(offline.fetched_at, old.fetched_at);
        assert!(!offline.last_attempt_succeeded);

        transport.mode.store(4, Ordering::SeqCst);
        let partial = client
            .refresh_cached_libbook(&cache, query.clone())
            .await
            .unwrap();
        assert!(!partial.complete, "{query:?}");
        assert_eq!(partial.publication, Some(CachePublication::Preserved));
        assert_eq!(partial.online_routes, [route]);
        assert_eq!(partial.result.scope, scope);
        let retained = read();
        assert_eq!(retained.payload, old.payload);
        assert_eq!(retained.fetched_at, old.fetched_at);

        transport.mode.store(7, Ordering::SeqCst);
        let empty = client
            .refresh_cached_libbook(&cache, query.clone())
            .await
            .unwrap();
        assert!(empty.complete);
        assert_eq!(empty.publication, Some(CachePublication::Stored));
        assert_eq!(empty.online_routes, [route]);
        let stored = read();
        assert_eq!(stored.scope, scope);
        assert!(stored.last_attempt_succeeded);
        assert_eq!(stored.completeness, CacheCompleteness::Complete);
        assert_eq!(stored.payload, expected_empty);
    }
    drop((cache, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 普通图书馆列表区分异常形状与显式空数组() {
    let root = test_root("libbook-list-shape");
    let (client, _, transport) = setup(&root);
    for mode in [4, 6, 7, 0] {
        transport.mode.store(mode, Ordering::SeqCst);
        let results = [
            client
                .libbook_libraries("2026-09-22")
                .await
                .map(|v| v.data.len()),
            client
                .libbook_areas("p1", Some("f1"), "2026-09-22")
                .await
                .map(|v| v.data.len()),
            client
                .libbook_seats("a1", "2026-09-22", "08:00", "09:00")
                .await
                .map(|v| v.data.len()),
        ];
        for result in results {
            match mode {
                0 => assert_eq!(result.unwrap(), 1),
                7 => assert_eq!(result.unwrap(), 0),
                _ => {
                    let error = result.unwrap_err().error;
                    assert_eq!(error.code, ubaa_core::facade::ErrorCode::UpstreamChanged);
                    assert_eq!(
                        error.diagnostic().reason.as_deref(),
                        Some("response_shape_invalid")
                    );
                }
            }
        }
    }
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 普通读取座位返回其他页时保留此前核实的缓存() {
    use ubaa_core::facade::CacheQuery;
    let root = test_root("observed-read");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    client.libbook_bookings(1, 20).await.unwrap();
    let query = CacheQuery::LibBookBookings { page: 1, limit: 20 };
    let before = client.read_cached_query(query.clone()).unwrap().unwrap();
    for (mode, expected) in [(2, (2, 20)), (8, (2, 20)), (9, (1, 10))] {
        transport.mode.store(mode, Ordering::SeqCst);
        let read = client.libbook_bookings(1, 20).await.unwrap();
        assert_eq!((read.data.page, read.data.limit), expected);
        assert!(!read.data.complete);
        let after = client.read_cached_query(query.clone()).unwrap().unwrap();
        assert_eq!(before.payload, after.payload);
    }
}
