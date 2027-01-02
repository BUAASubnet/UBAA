use super::*;
use ubaa_core::facade::{
    AccountKey, CacheCompleteness, CacheInvalidation, CacheLimits, CacheQuery, OfflineCache,
};
#[derive(Clone)]
struct CacheTransport {
    mode: Arc<AtomicUsize>,
}
#[async_trait]
impl HttpTransport for CacheTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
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
            "/venue-zhjs-server/api/orders/mine" if mode == 8 => {
                r#"{"code":200,"data":{"content":[],"number":0,"size":20}}"#
            }
            "/venue-zhjs-server/api/orders/mine" => orders_fixture(&url, mode),
            "/venue-zhjs-server/api/orders/9" => {
                r#"{"code":200,"data":{"id":9,"theme":"合成主题","orderStatus":1}}"#
            }
            "/venue-zhjs-server/api/orders/10" => {
                r#"{"code":200,"data":{"id":10,"theme":"另一场馆主题","orderStatus":1}}"#
            }
            _ => panic!("出现未授权的合成请求"),
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

fn orders_fixture(url: &url::Url, mode: usize) -> &'static str {
    if mode == 6 {
        r#"{"code":200,"data":{"number":0,"size":20}}"#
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

fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, CacheTransport) {
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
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
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let cache = OfflineCache::open(
        root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([4; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (client, cache, transport)
}
#[tokio::test]
async fn 普通读取订单内容缺失时保留此前核实的缓存() {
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
async fn 普通读取部分站点和未观测空订单保留原完整缓存() {
    let root = test_root("cgyy-ordinary-observation");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    assert!(client.cgyy_sites_observed().await.unwrap().data.1);
    assert!(client.cgyy_orders(0, 20).await.unwrap().data.complete);
    let orders = CacheQuery::CgyyOrders { page: 0, size: 20 };
    let prior = client.read_cached_query(orders.clone()).unwrap().unwrap();
    transport.mode.store(7, Ordering::SeqCst);
    assert!(!client.cgyy_sites_observed().await.unwrap().data.1);
    transport.mode.store(8, Ordering::SeqCst);
    let partial = client.cgyy_orders(0, 20).await.unwrap().data;
    assert_eq!(partial.content.len(), 0);
    assert!(!partial.complete);
    let saved = client.read_cached_query(orders).unwrap().unwrap();
    assert_eq!(saved.payload, prior.payload);
    assert_eq!(saved.completeness, CacheCompleteness::Complete);
    assert!(!saved.last_attempt_succeeded);
}

#[tokio::test]
async fn 订单失效清除所有分页并保留其他订单详情() {
    let root = ubaa_test_support::test_temp_dir("cgyy-orders-invalidate").unwrap();
    let (client, cache, _) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    for page in [0, 1] {
        client.cgyy_orders(page, 20).await.unwrap();
        assert!(
            client
                .read_cached_query(CacheQuery::CgyyOrders { page, size: 20 })
                .unwrap()
                .is_some()
        );
    }
    for order_id in [9, 10] {
        client.cgyy_order_detail(order_id).await.unwrap();
    }
    let detail = |order_id| {
        client
            .read_cached_query(CacheQuery::CgyyDetail { order_id })
            .unwrap()
    };
    assert!(detail(9).is_some());
    cache
        .invalidate(
            ConnectionMode::Direct,
            &CacheInvalidation::Cgyy { order_id: Some(9) },
        )
        .unwrap();
    assert!(detail(9).is_none());
    assert!(detail(10).is_some());
    for page in [0, 1] {
        assert!(
            client
                .read_cached_query(CacheQuery::CgyyOrders { page, size: 20 })
                .unwrap()
                .is_none()
        );
    }
}
