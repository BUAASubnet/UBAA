use super::*;
#[derive(Clone)]
struct RouteTransport {
    inner: CacheTransport,
    vpn: bool,
    activated: Arc<std::sync::atomic::AtomicBool>,
}
#[async_trait]
impl HttpTransport for RouteTransport {
    async fn execute(&self, mut request: HttpRequest) -> Result<HttpResponse> {
        let outer = request.url.clone();
        request.url =
            ubaa_core::facade::testing::from_webvpn_url(&outer).unwrap_or_else(|_| outer.clone());
        if request.url.contains("/pjxt/cas") {
            self.activated.store(true, Ordering::SeqCst);
        }
        if request.url.contains("getRequiredReviewsData") {
            if !self.vpn {
                return Err(ubaa_core::facade::testing::zero_byte_connect_error(
                    "合成断网",
                ));
            }
            assert!(
                self.activated.load(Ordering::SeqCst),
                "回退后须激活独立评教会话"
            );
        }
        let mut response = self.inner.execute(request).await?;
        response.final_url = outer;
        Ok(response)
    }
}
#[tokio::test]
async fn 评教课程网络失败回退后激活新路线并提交完整结果() {
    let root = test_root("evaluation-domain");
    let (client, cache, transport) = setup(&root);
    drop(client);
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: 1000,
        last_activity: 1001,
    };
    store
        .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
        .unwrap();
    let route = |vpn| RouteTransport {
        inner: transport.clone(),
        vpn,
        activated: Arc::default(),
    };
    let client = UbaaClient::with_routing(
        route(false),
        route(true),
        store,
        None,
        CountingProbe(Arc::default()),
    )
    .unwrap();
    client.bind_offline_cache(&cache).unwrap();
    client.remember_account_username("TEST-0001");
    let result = client.scan_evaluation().await.unwrap();
    assert_eq!(result.resolution.mode, ConnectionMode::WebVpn);
    assert!(result.resolution.diagnostic.used_fallback);
    assert_eq!(result.data.courses.len(), 1);
    let stored = cache
        .read(
            &ubaa_core::facade::CacheScope {
                route: ConnectionMode::Direct,
                query: ubaa_core::facade::CacheQuery::EvaluationCurrent,
            },
            chrono::Utc::now().timestamp(),
        )
        .unwrap()
        .unwrap();
    assert_eq!(stored.scope.route, ConnectionMode::WebVpn);
    assert_eq!(
        stored.completeness,
        ubaa_core::facade::CacheCompleteness::Complete
    );
    drop((client, cache));
    let _ = std::fs::remove_dir_all(root);
}
