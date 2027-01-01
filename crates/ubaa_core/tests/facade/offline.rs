use super::*;
use ubaa_core::facade::{AccountKey, CacheLimits, CachePayload, OfflineCache};

fn cached_client(
    root: &std::path::Path,
    requests: Arc<std::sync::Mutex<Vec<HttpRequest>>>,
) -> UbaaClient {
    cached_client_transport(root, OfflineTransport(requests))
}

fn cached_client_transport(
    root: &std::path::Path,
    transport: impl HttpTransport + 'static,
) -> UbaaClient {
    let store = EncryptedFileSessionStore::fixture(root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            None,
        ))
        .unwrap();
    UbaaClient::with_routing(
        transport,
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap()
}

#[test]
fn judge_summary_cache_keeps_expired_scope_and_persists_across_reopen() {
    let root = test_root("offline-judge");
    let requests = Arc::new(std::sync::Mutex::new(Vec::new()));
    let client = cached_client(&root, requests.clone());
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let result = runtime.block_on(client.scan_judge(true, false)).unwrap();
    assert_eq!(result.data.summaries.len(), 1);
    let scope = ubaa_core::facade::CacheScope {
        route: result.resolution.mode,
        query: ubaa_core::facade::CacheQuery::JudgeSummaries {
            include_expired: true,
        },
    };
    drop(cache);
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    assert_eq!(
        cache
            .read(&scope, chrono::Utc::now().timestamp())
            .unwrap()
            .unwrap()
            .payload,
        CachePayload::JudgeSummaries(result.data.summaries)
    );
    let other_scope = ubaa_core::facade::CacheScope {
        route: ConnectionMode::Direct,
        query: ubaa_core::facade::CacheQuery::JudgeSummaries {
            include_expired: false,
        },
    };
    assert!(
        cache
            .read(&other_scope, chrono::Utc::now().timestamp())
            .unwrap()
            .is_none()
    );
    drop(cache);
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct LateCacheTransport {
    inner: OfflineTransport,
    cache: OfflineCache,
}

#[async_trait]
impl HttpTransport for LateCacheTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if request.url.ends_with("assignment/index.jsp") {
            self.cache.deactivate().unwrap();
        }
        self.inner.execute(request).await
    }
}

#[test]
fn 希冀读取期间退出后拒绝迟到写回与事件() {
    let root = ubaa_test_support::test_temp_dir("judge-logout").unwrap();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        &AccountKey::from_bytes([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let client = cached_client_transport(
        &root,
        LateCacheTransport {
            inner: OfflineTransport(Arc::default()),
            cache: cache.clone(),
        },
    );
    client.bind_offline_cache(&cache).unwrap();
    let mut events = client.subscribe_events();
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(client.scan_judge(true, false)).unwrap();
    while let Some(event) = events.try_recv() {
        assert!(!matches!(
            event,
            ubaa_core::facade::CoreEvent::ResourceUpdated { .. }
        ));
    }
    cache.activate().unwrap();
    assert!(
        client
            .read_cached_query(ubaa_core::facade::CacheQuery::JudgeSummaries {
                include_expired: true
            })
            .unwrap()
            .is_none()
    );
}

#[derive(Clone)]
struct OfflineTransport(Arc<std::sync::Mutex<Vec<HttpRequest>>>);
#[async_trait]
impl HttpTransport for OfflineTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if request.url.contains("/personal/frontend/data/info") {
            return Ok(HttpResponse::new(
                200,
                request.url,
                r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院"}}}"#
                    .as_bytes()
                    .to_vec(),
            ));
        }
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.0.lock().unwrap().push(request.clone());
        if request.url.starts_with("https://sso.buaa.edu.cn/login?") {
            let mut response =
                ubaa_core::facade::testing::sso_fixture_response(302, request.url, Vec::new());
            response
                .headers
                .insert("Location".into(), vec!["https://judge.buaa.edu.cn/".into()]);
            return Ok(response);
        }
        let body = if request.url.contains("/serviceValidate?") {
            include_bytes!("../../../../fixtures/auth/userinfo-success.json").to_vec()
        } else if request.url == "https://judge.buaa.edu.cn/" {
            b"<html><body>ready</body></html>".to_vec()
        } else if request.url.contains("courselist.jsp?courseID=0") {
            br"<a href='courselist.jsp?courseID=12'>Fixture Course</a>".to_vec()
        } else if request.url.contains("courselist.jsp?courseID=12") {
            b"<html>selected</html>".to_vec()
        } else if request.url.ends_with("assignment/index.jsp") {
            include_bytes!("../../../../fixtures/readonly/judge-assignments.html").to_vec()
        } else if request.url.contains("assignment/index.jsp?assignID=101") {
            include_bytes!("../../../../fixtures/readonly/judge-detail.html").to_vec()
        } else {
            panic!("未预期的合成请求");
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200,
            request.url,
            body,
        ))
    }
}
