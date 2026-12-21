use super::*;
use ubaa_core::facade::{CacheError, CacheKey, CacheLimits, OfflineCache};
#[derive(Clone)]
struct Transport {
    calls: Arc<AtomicUsize>,
}
#[async_trait]
impl HttpTransport for Transport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        self.calls.fetch_add(1, Ordering::SeqCst);
        let url = url::Url::parse(&request.url).unwrap();
        assert!(matches!(
            url.path(),
            "/serviceValidate" | "/api/uc/userinfo"
        ));
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            200,
            request.url,
            include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec(),
        ))
    }
}
fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, Transport) {
    let store = FileSessionStore::new(root).unwrap();
    store
        .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1001,
            }),
            None,
        ))
        .unwrap();
    let cache = OfflineCache::open(
        root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([9; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let transport = Transport {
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
    (client, cache, transport)
}
#[test]
fn 本地控制记录损坏不阻断原在线读取且不保存新内容() {
    let root = test_root("cache-management-corrupt");
    let (client, cache, transport) = setup(&root);
    let db = rusqlite::Connection::open(
        root.join("business-cache/0123456789abcdef0123456789abcdef.sqlite"),
    )
    .unwrap();
    db.execute("UPDATE control SET body=?1", [vec![0_u8; 32]])
        .unwrap();
    drop(db);
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    let result = runtime
        .block_on(client.refresh_cached_profile(&cache))
        .unwrap();
    assert_eq!(result.save_error, Some(CacheError::Corrupt));
    assert_eq!(result.data.username.as_deref(), Some("fixture-user"));
    assert_eq!(transport.calls.load(Ordering::SeqCst), 2);
    assert_eq!(cache.usage(), Err(CacheError::Corrupt));
    let _ = std::fs::remove_dir_all(root);
}
