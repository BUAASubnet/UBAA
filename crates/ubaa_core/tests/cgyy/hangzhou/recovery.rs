use super::*;

#[path = "../../../../ubaa_test_support/src/test_tmp.rs"]
mod test_tmp;

struct RefreshingHangzhou {
    transport: HzTransport,
    cas_calls: Arc<std::sync::atomic::AtomicUsize>,
}

#[async_trait]
impl HttpTransport for RefreshingHangzhou {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        use std::sync::atomic::Ordering;
        use ubaa_core::facade::testing::{sso_fixture_response, sso_fixture_ticket};
        if request.url == CAS_LOGIN && self.cas_calls.fetch_add(1, Ordering::SeqCst) == 0 {
            return Ok(ok(
                &request.url,
                "<form><input name=\"execution\" value=\"fixture\"></form>",
            ));
        }
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        if request.url.contains("/serviceValidate") {
            return Ok(sso_fixture_response(
                200,
                request.url,
                r#"{"code":0,"data":{"username":"24000001","schoolid":"24000001","name":"合成学生"}}"#.as_bytes().to_vec(),
            ));
        }
        self.transport.execute(request).await
    }
}

#[tokio::test]
async fn 杭州主站未签发票据时两个读取入口均经_l1_重放() {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use ubaa_core::facade::UbaaClient;
    use ubaa_core::facade::testing::{
        DualSessionSnapshot, GatewayProbe, RouteConfig, RouteSessionSnapshot,
    };
    struct Campus;
    impl GatewayProbe for Campus {
        fn probe(&self, _: std::time::Duration) -> ubaa_core::facade::NetworkState {
            ubaa_core::facade::NetworkState::Campus
        }
    }
    for orders in [false, true] {
        let root = test_tmp::test_temp_dir("ubaa_hangzhou_l1").unwrap();
        let store = FileSessionStore::new(&root).unwrap();
        let now = chrono::Utc::now().timestamp();
        store
            .save_dual(&DualSessionSnapshot::new(
                Some(RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: now,
                    last_activity: now,
                }),
                None,
            ))
            .unwrap();
        let requests = Arc::new(Mutex::new(Vec::new()));
        let cas_calls = Arc::new(AtomicUsize::new(0));
        let client = UbaaClient::with_routing(
            RefreshingHangzhou {
                transport: HzTransport::new(Arc::clone(&requests), false),
                cas_calls: Arc::clone(&cas_calls),
            },
            HzTransport::new(Arc::new(Mutex::new(Vec::new())), false),
            store,
            RouteConfig::default(),
            Campus,
        )
        .unwrap();

        if orders {
            let result = client.hangzhou_cgyy_orders(0, 10).await.unwrap();
            assert_eq!(result.data.content[0].id, 9001);
            assert_eq!(result.resolution.mode, ConnectionMode::Direct);
        } else {
            let result = client.hangzhou_cgyy_sites().await.unwrap();
            assert_eq!(result.data[0].id, 701);
            assert_eq!(result.resolution.mode, ConnectionMode::Direct);
        }
        assert_eq!(cas_calls.load(Ordering::SeqCst), 2);
    }
}
