use super::*;
use ubaa_core::facade::{
    CacheError, CacheKey, CacheLimits, CachePayload, CachedMaskedProfile, OfflineCache,
    OfflineReadError, UserProfile,
};
#[derive(Clone)]
struct ProfileTransport {
    mode: Arc<AtomicUsize>,
    calls: Arc<AtomicUsize>,
    close: Arc<std::sync::Mutex<Option<OfflineCache>>>,
}
#[async_trait]
impl HttpTransport for ProfileTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let call = self.calls.fetch_add(1, Ordering::SeqCst);
        let mode = self.mode.load(Ordering::SeqCst);
        let url = url::Url::parse(&request.url).unwrap();
        if url.path() == "/api/login" {
            let body = if mode == 9 {
                b"synthetic-activation".to_vec()
            } else {
                Vec::new()
            };
            return Ok(HttpResponse::new(200, request.url, body));
        }
        assert_eq!(request.method, ubaa_core::facade::testing::HttpMethod::Get);
        assert_eq!(request.body, [] as [u8; 0]);
        assert!(url.path() == "/serviceValidate" || url.query().is_none());
        let info = url.path() == "/api/uc/userinfo";
        assert!(info || url.path() == "/serviceValidate");
        if info && let Some(cache) = self.close.lock().unwrap().take() {
            cache.deactivate().unwrap();
        }
        let body = if info && mode == 9 && call == 1 {
            r#"{"code":1,"data":{"name":"synthetic-first-profile"},"message":"synthetic-first-profile-response"}"#
        } else if info && mode == 9 {
            r#"{"code":0,"data":{"username":"another-user","name":"synthetic-other-profile"},"message":"synthetic-other-profile-response"}"#
        } else if (info && mode == 7) || (!info && mode == 8) {
            r#"{"code":0,"data":{}}"#
        } else if (info && mode == 2) || (!info && mode == 3) {
            r#"{"code":0,"data":{"username":"another-user"}}"#
        } else if info && mode == 4 {
            r#"{"code":0,"data":{"username":"fixture-user"}}"#
        } else {
            include_str!("../../../../../fixtures/auth/userinfo-success.json")
        };
        Ok(ubaa_core::facade::testing::sso_fixture_response(
            if info && mode == 1 {
                503
            } else if info && mode == 6 {
                401
            } else {
                200
            },
            request.url,
            body.as_bytes().to_vec(),
        ))
    }
}

#[tokio::test]
async fn 用户中心资料匹配才导出资料和激活链() {
    for mode in [0, 9] {
        let root = test_root(&format!("profile-diagnostic-identity-{mode}"));
        let (client, cache, transport) = setup(&root);
        transport.mode.store(mode, Ordering::SeqCst);
        let diagnostics = client.raw_diagnostics();
        diagnostics.enable();
        let result = client.refresh_cached_profile(&cache).await;
        let report = diagnostics.export_json();
        if mode == 9 {
            assert!(matches!(
                result,
                Err(OfflineReadError::IdentityMismatch { .. })
            ));
            assert_eq!(transport.calls.load(Ordering::SeqCst), 4);
            assert!(report.contains("/serviceValidate"));
            assert!(!report.contains("/api/uc/userinfo"));
            assert!(!report.contains("/api/login"));
        } else {
            assert!(result.is_ok());
            assert!(report.contains("/api/uc/userinfo"));
        }
        let _ = std::fs::remove_dir_all(root);
    }
}
fn setup(root: &std::path::Path) -> (UbaaClient, OfflineCache, ProfileTransport) {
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
    let transport = ProfileTransport {
        mode: Arc::new(AtomicUsize::new(0)),
        calls: Arc::new(AtomicUsize::new(0)),
        close: Arc::default(),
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
        CacheKey::new([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    (client, cache, transport)
}
#[test]
fn 离线资料保留在线展示字段() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let root = test_root("profile-display");
        let (client, cache, _) = setup(&root);
        let fresh = client.refresh_cached_profile(&cache).await.unwrap();
        let record = cache
            .read(
                &ubaa_core::facade::CacheScope {
                    route: ConnectionMode::Direct,
                    query: ubaa_core::facade::CacheQuery::DisplayProfile,
                },
                chrono::Utc::now().timestamp(),
            )
            .unwrap()
            .unwrap();
        let payload = serde_json::to_value(&record.payload).unwrap();
        let shown = &payload["DisplayProfile"];
        assert_eq!(shown["username"], fresh.data.username.unwrap());
        assert_eq!(shown["name"], fresh.data.name.unwrap());
        assert_eq!(shown["schoolId"], fresh.data.school_id.unwrap());
        assert_eq!(shown["phone"], fresh.data.phone.unwrap());
        assert_eq!(shown["email"], fresh.data.email.unwrap());
        drop(cache);
        drop(client);
        let _ = std::fs::remove_dir_all(root);
    });
}
#[test]
fn 资料缓存保留展示字段且失败保留成功范围() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        let root = test_root("profile-cache");
        let (client, cache, transport) = setup(&root);
        let fresh = client.refresh_cached_profile(&cache).await.unwrap();
        assert_eq!(fresh.data.username.as_deref(), Some("fixture-user"));
        assert_eq!(fresh.data.phone.as_deref(), Some("PHONE-REDACTED"));
        assert_eq!(transport.calls.load(Ordering::SeqCst), 2);
        let old = cache.read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp()).unwrap().unwrap();
        let CachePayload::DisplayProfile(value) = &old.payload else {
            panic!("资料类型错误")
        };
        let shown = value.clone().into_profile();
        assert_eq!(shown.username, fresh.data.username);
        assert_eq!(shown.name, fresh.data.name);
        assert_eq!(shown.school_id, fresh.data.school_id);
        assert_eq!(shown.phone, fresh.data.phone);
        assert_eq!(shown.email, fresh.data.email);
        assert!(shown.id_card_number.is_none());
        assert!(shown.id_card_type.is_none());
        assert!(
            cache
                .read(&ubaa_core::facade::CacheScope{route:ConnectionMode::WebVpn,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp())
                .unwrap()
                .is_some()
        );
        transport.mode.store(1, Ordering::SeqCst);
        assert!(client.refresh_cached_profile(&cache).await.is_err());
        let after = cache.read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp()).unwrap().unwrap();
        assert_eq!(old.payload, after.payload);
        assert_eq!(old.fetched_at, after.fetched_at);
        transport.mode.store(4, Ordering::SeqCst);
        client.refresh_cached_profile(&cache).await.unwrap();
        let CachePayload::DisplayProfile(value) = cache
            .read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp())
            .unwrap()
            .unwrap()
            .payload
        else {
            panic!("资料类型错误")
        };
        let shown = value.into_profile();
        assert_eq!(shown.name, None);
        assert_eq!(shown.school_id, None);
        transport.mode.store(6, Ordering::SeqCst);
        let failure = client.refresh_cached_profile(&cache).await;
        assert!(matches!(failure, Err(OfflineReadError::Read(error)) if error.error.code == ErrorCode::UpstreamChanged));
        assert!(cache.read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp()).unwrap().is_some());
        assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);
        let _ = std::fs::remove_dir_all(root);
    });
}
#[test]
fn 资料状态和响应均需身份核对且退出阻止迟到回写() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        for mode in [2, 3, 0] {
            let root = test_root(&format!("profile-fence-{mode}"));
            let (client, cache, transport) = setup(&root);
            transport.mode.store(mode, Ordering::SeqCst);
            if mode == 0 {
                *transport.close.lock().unwrap() = Some(cache.clone());
            }
            let result = client.refresh_cached_profile(&cache).await;
            if mode == 0 {
                assert!(matches!(
                    result,
                    Err(OfflineReadError::Cache(CacheError::Inactive))
                ));
            } else {
                assert!(matches!(
                    result,
                    Err(OfflineReadError::IdentityMismatch { .. })
                ));
            }
            assert!(matches!(
                cache.read(
                    &ubaa_core::facade::CacheScope {
                        route: ConnectionMode::Direct,
                        query: ubaa_core::facade::CacheQuery::DisplayProfile
                    },
                    chrono::Utc::now().timestamp()
                ),
                Err(CacheError::Inactive)
            ));
            assert_eq!(
                transport.calls.load(Ordering::SeqCst),
                if mode == 3 { 1 } else { 2 }
            );
            let _ = std::fs::remove_dir_all(root);
        }
    });
}
#[test]
fn 资料遮罩按字符处理短值并拒绝额外持久字段() {
    let value = CachedMaskedProfile::from_profile(&UserProfile {
        username: Some(" 小明 ".into()),
        name: Some("张三丰".into()),
        school_id: Some("  ".into()),
        ..Default::default()
    });
    assert_eq!(value.masked_username(), Some("***"));
    assert_eq!(value.masked_name(), Some("张***丰"));
    assert_eq!(value.masked_school_id(), None);
    assert!(serde_json::from_str::<CachedMaskedProfile>(r#"{"maskedUsername":"f***r","maskedName":null,"maskedSchoolId":null,"phone":"不应接受"}"#).is_err());
}

#[test]
fn 资料持久入口拒绝未遮罩载荷且重开保留原范围() {
    use ubaa_core::facade::{CacheCompleteness, CacheQuery, CacheScope, OfflineRepository};
    let root = test_root("profile-payload");
    std::fs::create_dir_all(&root).unwrap();
    let account = "0123456789abcdef0123456789abcdef";
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::MaskedProfile,
    };
    let mut repo = OfflineRepository::open(
        &root,
        account,
        CacheKey::new([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let ticket = repo.begin_read(scope.clone()).unwrap();
    let malformed = serde_json::from_str::<CachedMaskedProfile>(
        r#"{"maskedUsername":"完整账号","maskedName":null,"maskedSchoolId":null}"#,
    )
    .unwrap();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::MaskedProfile(malformed),
            100,
            CacheCompleteness::Complete
        ),
        Err(CacheError::InvalidInput)
    );
    let good = CachedMaskedProfile::from_profile(&UserProfile {
        username: Some("fixture-user".into()),
        ..Default::default()
    });
    let _ = repo
        .publish(
            &ticket,
            CachePayload::MaskedProfile(good.clone()),
            101,
            CacheCompleteness::Complete,
        )
        .unwrap();
    let _new = repo.begin_read(scope.clone()).unwrap();
    assert_eq!(
        repo.publish(
            &ticket,
            CachePayload::MaskedProfile(good.clone()),
            102,
            CacheCompleteness::Complete
        ),
        Err(CacheError::Superseded)
    );
    drop(repo);
    let cache = OfflineCache::open(
        &root,
        account,
        "fixture-user",
        CacheKey::new([6; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let record = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: ubaa_core::facade::CacheQuery::MaskedProfile,
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(record.fetched_at, 101);
    assert_eq!(record.payload, CachePayload::MaskedProfile(good));
    let _ = std::fs::remove_dir_all(root);
}

#[test]
fn 资料缺少身份不能冒认另一账号或清除既有缓存() {
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap();
    runtime.block_on(async {
        for mode in [7,8] {
            let root = test_root(&format!("profile-missing-{mode}"));
            let (client, cache, transport) = setup(&root);
            client.refresh_cached_profile(&cache).await.unwrap();
            let old = cache.read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp()).unwrap().unwrap();
            transport.mode.store(mode, Ordering::SeqCst);
            let result = client.refresh_cached_profile(&cache).await;
            assert!(matches!(result, Err(OfflineReadError::Read(error)) if error.error.code == ErrorCode::UpstreamChanged));
            let kept = cache.read(&ubaa_core::facade::CacheScope{route:ConnectionMode::Direct,query:ubaa_core::facade::CacheQuery::DisplayProfile},chrono::Utc::now().timestamp()).unwrap().unwrap();
            assert_eq!(kept.payload, old.payload); assert_eq!(kept.fetched_at, old.fetched_at);
            assert_eq!(transport.calls.load(Ordering::SeqCst), if mode == 8 {3} else {4});
            let _ = std::fs::remove_dir_all(root);
        }
    });
}
