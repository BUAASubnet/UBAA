use super::*;
use ubaa_core::facade::{
    CacheCompleteness, CacheError, CacheInvalidation, CacheKey, CacheLimits, CachePayload,
    CachePublication, CgyyCacheQuery, CgyyReadData, OfflineCache,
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
        let url = url::Url::parse(&request.url).unwrap();
        let path = url.path();
        if path == "/serviceValidate" {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                request.url,
                include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec(),
            ));
        }
        if path.ends_with("/sso/manageLogin") {
            let mut response =
                ubaa_core::facade::testing::sso_fixture_response(200, request.url, Vec::new());
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["sso_buaa_zhjs_token=synthetic; Path=/".into()],
            );
            return Ok(response);
        }
        if path.ends_with("/api/login") {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                request.url,
                br#"{"code":200,"data":{"token":{"access_token":"synthetic"}}}"#.to_vec(),
            ));
        }
        let mode = self.mode.load(Ordering::SeqCst);
        let body = match path {
            "/venue-zhjs-server/api/front/website/venues" if mode == 7 => {
                r#"{"code":200,"data":[null,{"siteName":"合成站点"}]}"#
            }
            "/venue-zhjs-server/api/front/website/venues" => {
                r#"{"code":200,"data":[{"id":4,"siteName":"二层","venueName":"示例研讨室","campusName":"沙河校区","seatCount":20},{"id":5,"siteName":"三层","venueName":"另一研讨室","campusName":"学院路校区","seatCount":12}]}"#
            }
            "/venue-zhjs-server/api/codes" => {
                r#"{"code":200,"data":[{"key":3,"name":"合成用途类"}]}"#
            }
            "/venue-zhjs-server/api/reservation/day/info" => {
                if url
                    .query_pairs()
                    .any(|(name, value)| name == "venueSiteId" && value == "5")
                {
                    let body = include_str!("../../../../fixtures/readonly/cgyy-day.json")
                        .replace("\"venueSiteId\":4", "\"venueSiteId\":5")
                        .replace("示例房间", "另一场馆房间");
                    return Ok(HttpResponse::new(200, request.url, body.into_bytes()));
                }
                include_str!("../../../../fixtures/readonly/cgyy-day.json")
            }
            "/venue-zhjs-server/api/orders/mine" if mode == 8 => {
                r#"{"code":200,"data":{"content":[],"number":0,"size":20}}"#
            }
            "/venue-zhjs-server/api/orders/mine" => orders_fixture(&url, mode),
            "/venue-zhjs-server/api/orders/9" => {
                if mode == 4 {
                    r#"{"code":200,"data":null}"#
                } else {
                    r#"{"code":200,"data":{"id":9,"theme":"合成主题","orderStatus":1}}"#
                }
            }
            "/venue-zhjs-server/api/orders/10" => {
                r#"{"code":200,"data":{"id":10,"theme":"另一场馆主题","orderStatus":1}}"#
            }
            _ => panic!("出现未授权的合成请求"),
        };
        if mode == 2 || (mode == 1 && path.ends_with("/api/codes")) {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                503,
                request.url,
                b"synthetic".to_vec(),
            ));
        }
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

fn orders_fixture(url: &url::Url, mode: usize) -> &'static str {
    if mode == 5 {
        r#"{"code":200,"data":{"content":[],"number":9,"size":20}}"#
    } else if mode == 6 {
        r#"{"code":200,"data":{"number":0,"size":20}}"#
    } else if mode == 3 {
        r#"{"code":200,"data":null}"#
    } else {
        let page = url
            .query_pairs()
            .find(|(name, _)| name == "page")
            .unwrap()
            .1;
        match page.as_ref() {
            "0" => include_str!("../../../../fixtures/readonly/cgyy-orders.json"),
            "1" => {
                r#"{"code":200,"data":{"totalElements":21,"totalPages":2,"size":20,"number":1,"content":[{"id":10,"orderStatus":1}]}}"#
            }
            _ => panic!("夹具仅提供首屏和次页"),
        }
    }
}

#[tokio::test]
async fn 同账号研讨室场馆订单和页号独立且失效不删另一场馆和订单() {
    let root = test_root("cgyy-cache-query-source");
    let (client, cache, _) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    let day = |site_id| CgyyCacheQuery::Day {
        site_id,
        date: "2026-03-29".into(),
    };
    let detail = |order_id| CgyyCacheQuery::Detail { order_id };
    let orders = |page| CgyyCacheQuery::Orders { page, size: 20 };
    for query in [
        CgyyCacheQuery::Sites,
        day(4),
        day(5),
        detail(9),
        detail(10),
        orders(0),
        orders(1),
    ] {
        let refreshed = client.refresh_cached_cgyy(&cache, query).await.unwrap();
        assert!(refreshed.complete);
        assert_eq!(refreshed.publication, Some(CachePublication::Stored));
    }

    let read = |query: CgyyCacheQuery| {
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (query).cache_query(),
                },
                chrono::Utc::now().timestamp(),
            )
            .unwrap()
    };
    let CachePayload::CgyySites(sites) = read(CgyyCacheQuery::Sites).unwrap().payload else {
        panic!("应读取场馆目录");
    };
    assert_eq!(
        sites
            .iter()
            .map(|site| (site.id, site.campus_name.as_str()))
            .collect::<Vec<_>>(),
        [(4, "沙河校区"), (5, "学院路校区")],
    );
    for site in [4, 5] {
        let CachePayload::CgyyDay(saved) = read(day(site)).unwrap().payload else {
            panic!("应读取请求场馆的日表");
        };
        assert_eq!(saved.venue_site_id, site);
        let via_client = client
            .read_cached_query(ubaa_core::facade::CacheQuery::CgyyDay {
                site_id: site,
                date: "2026-03-29".into(),
            })
            .unwrap()
            .expect("UbaaClient::read_cached_query must return MemoryOnly CgyyDay");
        assert!(
            matches!(via_client.payload, CachePayload::CgyyDay(ref d) if d.venue_site_id == site)
        );
    }
    for (page, order) in [(0, 9), (1, 10)] {
        let CachePayload::CgyyOrders(saved) = read(orders(page)).unwrap().payload else {
            panic!("应读取请求页的订单");
        };
        assert_eq!(saved.number, page);
        assert_eq!(saved.content[0].id, order);
        let CachePayload::CgyyDetail(saved) = read(detail(order)).unwrap().payload else {
            panic!("应读取请求订单的详情");
        };
        assert_eq!(saved.id, order);
    }
    let other_day = read(day(5)).unwrap().payload;
    let other_order = read(detail(10)).unwrap().payload;
    cache
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy {
                site_id: Some(4),
                date: Some("2026-03-29".into()),
                order_id: Some(9),
            },
        )
        .unwrap();
    assert!(read(day(4)).is_none());
    assert!(
        client
            .read_cached_query(ubaa_core::facade::CacheQuery::CgyyDay {
                site_id: 4,
                date: "2026-03-29".into(),
            })
            .unwrap()
            .is_none()
    );
    assert!(read(detail(9)).is_none());
    assert_eq!(read(day(5)).unwrap().payload, other_day);
    assert_eq!(read(detail(10)).unwrap().payload, other_order);
    drop((cache, client));
    std::fs::remove_dir_all(root).unwrap();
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
fn 研讨室五范围持久化且错日期与失败不覆盖() {
    let root = test_root("cgyy-cache");
    let (mut client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    for query in [
        CgyyCacheQuery::Sites,
        CgyyCacheQuery::Purposes,
        CgyyCacheQuery::Day {
            site_id: 4,
            date: "2026-03-29".into(),
        },
        CgyyCacheQuery::Orders { page: 0, size: 20 },
        CgyyCacheQuery::Detail { order_id: 9 },
    ] {
        let online = runtime
            .block_on(client.refresh_cached_cgyy(&cache, query.clone()))
            .unwrap();
        assert!(online.complete);
        assert_eq!(online.publication, Some(CachePublication::Stored));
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
        if query != CgyyCacheQuery::Purposes {
            transport.mode.store(2, Ordering::SeqCst);
            assert!(
                runtime
                    .block_on(client.refresh_cached_cgyy(&cache, query.clone()))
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
            transport.mode.store(0, Ordering::SeqCst);
        }
    }
    check_replacement(&mut client, &cache, &runtime, &transport);
    let before = transport.calls.load(Ordering::SeqCst);
    assert!(
        runtime
            .block_on(
                client.refresh_cached_cgyy(&cache, CgyyCacheQuery::Orders { page: -1, size: 20 })
            )
            .is_err()
    );
    assert_eq!(transport.calls.load(Ordering::SeqCst), before);
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 用途静态回退不替代动态完整记录且首次回退标部分() {
    let root = test_root("cgyy-cache-fallback");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime
        .block_on(client.refresh_cached_cgyy(&cache, CgyyCacheQuery::Purposes))
        .unwrap();
    transport.mode.store(1, Ordering::SeqCst);
    let fallback = runtime
        .block_on(client.refresh_cached_cgyy(&cache, CgyyCacheQuery::Purposes))
        .unwrap();
    assert!(!fallback.complete);
    assert_eq!(fallback.publication, Some(CachePublication::Preserved));
    let CgyyReadData::Purposes(value) = fallback.result.data else {
        panic!("必须为用途")
    };
    assert_eq!(
        value.source,
        ubaa_core::facade::CgyyPurposeSource::StaticFallback
    );
    let record = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (CgyyCacheQuery::Purposes).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(record.completeness, CacheCompleteness::Complete);
    let CachePayload::CgyyPurposes(value) = record.payload else {
        panic!("必须为用途")
    };
    assert_eq!(value.items[0].name, "合成用途类");
    cache.clear().unwrap();
    let first = runtime
        .block_on(client.refresh_cached_cgyy(&cache, CgyyCacheQuery::Purposes))
        .unwrap();
    assert_eq!(first.publication, Some(CachePublication::Stored));
    assert_eq!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (CgyyCacheQuery::Purposes).cache_query()
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .unwrap()
            .completeness,
        CacheCompleteness::Partial
    );
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

fn check_replacement(
    client: &mut UbaaClient,
    cache: &OfflineCache,
    runtime: &tokio::runtime::Runtime,
    transport: &CacheTransport,
) {
    let wrong = CgyyCacheQuery::Day {
        site_id: 4,
        date: "2026-03-30".into(),
    };
    let result = runtime
        .block_on(client.refresh_cached_cgyy(cache, wrong.clone()))
        .unwrap();
    assert!(!result.complete);
    assert_eq!(result.result.save_error, Some(CacheError::InvalidInput));
    assert!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (wrong).cache_query()
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_none()
    );
    assert!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (CgyyCacheQuery::Orders { page: 1, size: 20 }).cache_query()
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .is_none()
    );
    transport.mode.store(3, Ordering::SeqCst);
    runtime
        .block_on(client.refresh_cached_cgyy(cache, CgyyCacheQuery::Orders { page: 0, size: 20 }))
        .unwrap();
    let CachePayload::CgyyOrders(empty) = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (CgyyCacheQuery::Orders { page: 0, size: 20 }).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("必须为订单")
    };
    assert_eq!(empty.content, [] as [ubaa_core::facade::CachedCgyyOrder; 0]);
    transport.mode.store(4, Ordering::SeqCst);
    let empty_detail = runtime
        .block_on(client.refresh_cached_cgyy(cache, CgyyCacheQuery::Detail { order_id: 9 }))
        .expect_err("缺失目标身份必须作为读取错误，不能返回编号0的成功详情");
    assert!(matches!(
        empty_detail,
        ubaa_core::facade::OfflineReadError::Read(error)
            if error.error.code == ErrorCode::UpstreamChanged
    ));
    let CachePayload::CgyyDetail(old) = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (CgyyCacheQuery::Detail { order_id: 9 }).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("必须为详情")
    };
    assert_eq!(old.id, 9);
}

#[test]
fn 订单缓存不接收错页和缺集合且非首页空页沿请求回退() {
    let root = test_root("cgyy-cache-page-scope");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let query = CgyyCacheQuery::Orders { page: 0, size: 20 };
    runtime
        .block_on(client.refresh_cached_cgyy(&cache, query.clone()))
        .unwrap();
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
    for mode in [5, 6] {
        transport.mode.store(mode, Ordering::SeqCst);
        let result = runtime
            .block_on(client.refresh_cached_cgyy(&cache, query.clone()))
            .unwrap();
        assert!(!result.complete);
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
    }
    transport.mode.store(3, Ordering::SeqCst);
    let query = CgyyCacheQuery::Orders { page: 3, size: 10 };
    let result = runtime
        .block_on(client.refresh_cached_cgyy(&cache, query.clone()))
        .unwrap();
    assert!(result.complete);
    assert!(result.result.save_error.is_none());
    let CachePayload::CgyyOrders(page) = cache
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
        panic!("必须为订单页")
    };
    assert_eq!((page.number, page.size), (3, 10));
    assert_eq!(page.content, [] as [ubaa_core::facade::CachedCgyyOrder; 0]);
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 普通读取订单内容缺失时保留此前核实的缓存() {
    use ubaa_core::facade::CacheQuery;
    let root = test_root("observed-read");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    client.cgyy_orders(0, 20).await.unwrap();
    let query = CacheQuery::CgyyOrders { page: 0, size: 20 };
    let before = client.read_cached_query(query.clone()).unwrap().unwrap();
    transport.mode.store(6, Ordering::SeqCst);
    let _ = client.cgyy_orders(0, 20).await;
    let after = client.read_cached_query(query).unwrap().unwrap();
    assert_eq!(before.payload, after.payload);
}

#[tokio::test]
async fn 普通读取场馆与用途后离线可读且降级用途保留来源() {
    let root = test_root("cgyy-read-facade-cache");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    let sites = client.cgyy_sites().await.unwrap();
    assert_eq!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (CgyyCacheQuery::Sites).cache_query()
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .unwrap()
            .payload,
        CachePayload::CgyySites(sites.data)
    );
    transport.mode.store(1, Ordering::SeqCst);
    let fallback = client.cgyy_purpose_types_diagnostics().await.unwrap();
    let cached = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: (CgyyCacheQuery::Purposes).cache_query(),
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(cached.payload, CachePayload::CgyyPurposes(fallback.data));
    assert_eq!(cached.completeness, CacheCompleteness::Partial);
    transport.mode.store(0, Ordering::SeqCst);
    client.cgyy_purpose_types().await.unwrap();
    assert_eq!(
        cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: (CgyyCacheQuery::Purposes).cache_query()
                },
                chrono::Utc::now().timestamp()
            )
            .unwrap()
            .unwrap()
            .completeness,
        CacheCompleteness::Complete
    );
}

#[tokio::test]
async fn 普通读取部分站点和未观测空订单保留原完整缓存() {
    use ubaa_core::facade::CacheQuery;

    let root = test_root("cgyy-ordinary-observation");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    assert!(client.cgyy_sites_observed().await.unwrap().data.1);
    assert!(client.cgyy_orders(0, 20).await.unwrap().data.complete);
    let orders = CacheQuery::CgyyOrders { page: 0, size: 20 };
    for (query, failed_mode) in [(CacheQuery::CgyySites, 7), (orders, 8)] {
        let prior = client.read_cached_query(query.clone()).unwrap().unwrap();
        transport.mode.store(failed_mode, Ordering::SeqCst);
        if failed_mode == 7 {
            assert!(!client.cgyy_sites_observed().await.unwrap().data.1);
        } else {
            let partial = client.cgyy_orders(0, 20).await.unwrap().data;
            assert_eq!(partial.content, []);
            assert!(!partial.complete);
        }
        let saved = client.read_cached_query(query).unwrap().unwrap();
        assert_eq!(saved.payload, prior.payload);
        assert_eq!(saved.completeness, CacheCompleteness::Complete);
        assert!(!saved.last_attempt_succeeded);
    }
}
