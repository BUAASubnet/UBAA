use super::*;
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
            "/v4/Space/seat" => {
                assert_eq!(input["id"], "a1");
                assert_eq!(input["start_time"], "08:00");
                assert_eq!(input["end_time"], "09:00");
                r#"{"code":1,"data":{"list":[{"id":"s1","status":"1","name":"合成座位"}]}}"#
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
fn setup(root: &std::path::Path) -> (UbaaClient, CacheTransport) {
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
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        CountingTransport(Arc::new(AtomicUsize::new(0))),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        NeverProbe,
    )
    .unwrap();
    (client, transport)
}

#[tokio::test]
async fn 普通图书馆列表区分异常形状与显式空数组() {
    let root = test_root("libbook-list-shape");
    let (client, transport) = setup(&root);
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
