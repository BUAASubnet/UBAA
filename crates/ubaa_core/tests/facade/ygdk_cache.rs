use super::*;
use ubaa_core::facade::{CacheKey, CacheLimits, CachePayload, CachePublication, OfflineCache};
#[derive(Clone)]
struct CacheTransport {
    mode: Arc<AtomicUsize>,
    calls: Arc<AtomicUsize>,
    records_calls: Arc<AtomicUsize>,
    cache_root: Arc<std::path::PathBuf>,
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
        let mode = self.mode.load(Ordering::SeqCst);
        let classify = if mode == 3 { 2 } else { 1 };
        if path == "/uc/api/oauth/index" {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                "https://ygdk.buaa.edu.cn/#/home?code=synthetic",
                Vec::new(),
            ));
        }
        let body = match path {
            "/serviceValidate" => include_str!("../../../../fixtures/auth/userinfo-success.json").to_owned(),
            "/api/Front/Clockin/User/campusAppLogin" => r#"{"code":1,"result":{"uid":1,"token":"synthetic"}}"#.into(),
            "/api/Front/Clockin/Classify/getList" => serde_json::json!({"code":1,"result":{"list":[{"classify_id":classify,"name":"合成体育"}]}}).to_string(),
            "/api/Front/Clockin/Item/getList" => r#"{"code":1,"result":{"list":[{"item_id":2,"name":"合成跑步"}]}}"#.into(),
            "/api/Front/Clockin/Clockin/getCount" if mode == 8 => return Ok(HttpResponse::new(503, request.url, vec![])),
            "/api/Front/Clockin/Clockin/getCount" if mode == 9 => r#"{"code":1,"result":{"week_count":0}}"#.into(),
            "/api/Front/Clockin/Clockin/getCount" => r#"{"code":1,"result":{"term_count":3,"week_count":2}}"#.into(),
            "/api/Front/Clockin/Term/get" => r#"{"code":1,"result":{"term_id":7,"name":"合成学期"}}"#.into(),
            "/api/Front/Clockin/Clockin/getList" => {
                self.records_calls.fetch_add(1, Ordering::SeqCst);
                if mode == 6 || mode == 7 {
                    let mut repo = ubaa_core::facade::OfflineRepository::open(
                        &self.cache_root,
                        "0123456789abcdef0123456789abcdef",
                        CacheKey::new([4; 32]),
                        CacheLimits::default(),
                    )
                    .unwrap();
                    let _ = repo.invalidate(
                        ConnectionMode::Direct,
                        &ubaa_core::facade::CacheInvalidation::Ygdk { classify_id: 1 },
                    );
                }

                let query: std::collections::HashMap<_, _> = url.query_pairs().collect();
                let form: std::collections::HashMap<_, _> = url::form_urlencoded::parse(&request.body).collect();
                for key in ["page", "limit", "classify_id", "user_id"] { assert_eq!(query.get(key), form.get(key)); }
                assert_eq!(query.get("classify_id").unwrap(), &classify.to_string());
                assert!(!query.contains_key("token"));
                if mode == 1 || mode == 7 { return Ok(ubaa_core::facade::testing::sso_fixture_response(503, request.url, Vec::new())); }
                if mode == 2 { r#"{"code":1,"result":{}}"#.into() }
                else if mode == 4 { r#"{"code":1,"result":{"list":[],"total":0}}"#.into() }
                else { r#"{"code":1,"result":{"list":[{"record_id":11,"item_id":2,"place":"合成操场","images":["https://synthetic.invalid/photo"]}],"total":30}}"#.into() }
            }
            _ => panic!("出现非只读合成请求"),
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200,
            request.url,
            body.into_bytes(),
        ))
    }
}
fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, CacheTransport) {
    let store = FileSessionStore::new(root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: ConnectionMode::Direct,
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let transport = CacheTransport {
        mode: Arc::new(AtomicUsize::new(0)),
        calls: Arc::new(AtomicUsize::new(0)),
        records_calls: Arc::new(AtomicUsize::new(0)),
        cache_root: Arc::new(root.to_owned()),
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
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
fn 阳光记录按分类页码隔离且失败不抹旧记录或保存照片地址() {
    let root = test_root("ygdk-record-cache");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let fresh = runtime
        .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
        .unwrap();
    assert!(fresh.complete);
    let old = cache
        .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
        .unwrap()
        .unwrap();
    let CachePayload::YgdkRecords(saved) = &old.payload else {
        panic!("必须为阳光记录")
    };
    assert_eq!(saved.content[0].image_count, 1);
    assert!(!serde_json::to_string(saved).unwrap().contains("https://"));
    assert!(
        cache
            .read_ygdk_records(ConnectionMode::Direct, 2, 2, 5)
            .unwrap()
            .is_none()
    );
    assert!(
        cache
            .read_ygdk_records(ConnectionMode::Direct, 1, 1, 5)
            .unwrap()
            .is_none()
    );
    assert!(
        cache
            .read_ygdk_records(ConnectionMode::WebVpn, 1, 2, 5)
            .unwrap()
            .is_some()
    );
    transport.mode.store(1, Ordering::SeqCst);
    assert!(
        runtime
            .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
            .is_err()
    );
    transport.mode.store(2, Ordering::SeqCst);
    let partial = runtime
        .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
        .unwrap();
    assert!(!partial.complete);
    assert_eq!(partial.publication, Some(CachePublication::Preserved));
    assert_eq!(
        cache
            .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
            .unwrap()
            .unwrap()
            .payload,
        old.payload
    );
    transport.mode.store(3, Ordering::SeqCst);
    runtime
        .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
        .unwrap();
    let CachePayload::YgdkRecordsSelection(selected) = cache
        .read_ygdk_records_selection(ConnectionMode::Direct)
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("必须为分类索引")
    };
    assert_eq!(selected.classify_id, 2);
    assert!(
        cache
            .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
            .unwrap()
            .is_some()
    );
    transport.mode.store(4, Ordering::SeqCst);
    runtime
        .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
        .unwrap();
    let CachePayload::YgdkRecords(empty) = cache
        .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
        .unwrap()
        .unwrap()
        .payload
    else {
        panic!("必须为记录")
    };
    assert_eq!(empty.content.len(), 0);
    let before = transport.calls.load(Ordering::SeqCst);
    assert!(
        runtime
            .block_on(client.refresh_cached_ygdk_records(&cache, 0, 5))
            .is_err()
    );
    assert_eq!(transport.calls.load(Ordering::SeqCst), before);
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 阳光分类索引被替代后旧请求不能发布数据页() {
    let root = test_root("ygdk-record-parent-fence");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime
        .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
        .unwrap();
    let _old = cache
        .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
        .unwrap()
        .unwrap();
    for mode in [6, 7] {
        transport.mode.store(mode, Ordering::SeqCst);
        let error = runtime
            .block_on(client.refresh_cached_ygdk_records(&cache, 2, 5))
            .unwrap_err();
        if mode == 6 {
            assert!(matches!(
                error,
                ubaa_core::facade::OfflineReadError::Cache(
                    ubaa_core::facade::CacheError::Superseded
                )
            ));
        }
        let current = cache
            .read_ygdk_records(ConnectionMode::Direct, 1, 2, 5)
            .unwrap();
        assert!(current.is_none());
    }
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 阳光概览记录匹配入口在路线或分类变化时拒绝业务记录请求() {
    let root = test_root("ygdk-overview-matching");
    let (client, cache, transport) = setup(&root);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let calls = transport.calls.load(Ordering::SeqCst);
    assert!(
        runtime
            .block_on(client.refresh_cached_ygdk_records_for_overview(
                &cache,
                ConnectionMode::WebVpn,
                1,
                1,
                20
            ))
            .is_err()
    );
    assert_eq!(transport.calls.load(Ordering::SeqCst), calls);
    transport.mode.store(3, Ordering::SeqCst);
    assert!(
        runtime
            .block_on(client.refresh_cached_ygdk_records_for_overview(
                &cache,
                ConnectionMode::Direct,
                1,
                1,
                20
            ))
            .is_err()
    );
    assert!(
        cache
            .read_ygdk_records_selection(ConnectionMode::Direct)
            .unwrap()
            .is_none()
    );
    assert_eq!(transport.records_calls.load(Ordering::SeqCst), 0);
    let result = runtime
        .block_on(client.refresh_cached_ygdk_records_for_overview(
            &cache,
            ConnectionMode::Direct,
            2,
            1,
            20,
        ))
        .unwrap();
    assert_eq!(result.selection.classify_id, 2);
    drop(cache);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 普通读取统计不可用时保留已核实的阳光次数() {
    use chrono::Datelike;
    use ubaa_core::facade::CacheQuery;
    let root = test_root("ygdk-observed-read");
    let (client, cache, transport) = setup(&root);
    client.bind_offline_cache(&cache).unwrap();
    client.ygdk_overview().await.unwrap();
    let day = chrono::Utc::now()
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .date_naive();
    let week_start =
        (day - chrono::Days::new(u64::from(day.weekday().num_days_from_monday()))).to_string();
    let query = CacheQuery::YgdkOverviewPeriod {
        classify_id: 1,
        term_id: Some(7),
        week_start,
    };
    transport.mode.store(8, Ordering::SeqCst);
    let online = client.ygdk_overview().await.unwrap().data;
    assert!(!online.complete);
    assert!(online.retained_counts);
    assert_eq!(online.summary.term_count, 3);
    assert_eq!(online.summary.week_count, Some(2));

    transport.mode.store(9, Ordering::SeqCst);
    let online = client.ygdk_overview().await.unwrap().data;
    assert!(!online.complete);
    assert_eq!(online.summary.term_count, 3);
    assert_eq!(online.summary.week_count, Some(0));
    let persisted = client.read_cached_query(query.clone()).unwrap().unwrap();
    assert_eq!(
        persisted.completeness,
        ubaa_core::facade::CacheCompleteness::Partial
    );
    let CachePayload::YgdkOverview(persisted) = persisted.payload else {
        panic!("阳光概览缓存类型不符");
    };
    assert_eq!(persisted.summary, online.summary);
    cache.clear().unwrap();
    client.ygdk_overview().await.unwrap();
    let partial = client.read_cached_query(query).unwrap().unwrap();
    assert_eq!(
        partial.completeness,
        ubaa_core::facade::CacheCompleteness::Partial
    );
    let CachePayload::YgdkOverview(overview) = partial.payload else {
        panic!("阳光概览缓存类型不符");
    };
    assert!(overview.summary.term_count_unobserved);
}
