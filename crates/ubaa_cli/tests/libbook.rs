use std::{sync::Mutex, time::Duration};
use ubaa_command as command;
use ubaa_core::facade::{self as core, CacheKey, CacheLimits, ErrorCode, OfflineCache};

#[tokio::test]
async fn 带缓存的图书馆命令列表区分异常形状与显式空数组() {
    use ubaa_command::RoutedCliBackend;
    use ubaa_test_support::{FileSessionStore, GatewayProbe, MockTransport};

    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: Duration) -> core::NetworkState {
            panic!("固定路线不探测")
        }
    }

    let root = ubaa_test_support::test_temp_dir("command-libbook-list-shape").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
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
    let transport = libbook_list_shape_transport();
    let client = core::UbaaClient::with_routing(
        transport.clone(),
        MockTransport::new([]),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        NoProbe,
    )
    .unwrap();
    let cache = OfflineCache::open(
        &root,
        "0123456789abcdef0123456789abcdef",
        "fixture-user",
        CacheKey::new([8; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    cache.activate().unwrap();
    client.bind_offline_cache(&cache).unwrap();
    client.remember_account_username("fixture-user");
    let control = command::CommandControl::default();
    let transfer = Mutex::new(None);
    let mut backend = command::CommandBackend::new(&client, Some(cache), &control, &transfer);
    for complete in [false, true] {
        let results = [
            backend
                .libbook_libraries("2026-09-22")
                .await
                .map(|v| v.data.len()),
            backend
                .libbook_areas("p1", Some("f1"), "2026-09-22")
                .await
                .map(|v| v.data.len()),
            backend
                .libbook_seats("a1", "2026-09-22", "08:00", "09:00")
                .await
                .map(|v| v.data.len()),
        ];
        for result in results {
            if complete {
                assert_eq!(result.unwrap(), 0);
            } else {
                let result = result.unwrap_err();
                assert_eq!(
                    result.resolution.unwrap().mode,
                    core::ConnectionMode::Direct
                );
                assert_eq!(result.error.code, ErrorCode::UpstreamChanged);
                assert_eq!(
                    result.error.diagnostic().reason.as_deref(),
                    Some("response_shape_invalid")
                );
            }
        }
    }
    transport.assert_exhausted().unwrap();
}

fn libbook_list_shape_transport() -> ubaa_test_support::MockTransport {
    use ubaa_test_support::{ExpectedRequest, HttpMethod, MockTransport};

    let status = "https://sso.buaa.edu.cn/serviceValidate?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp&ticket=ST-fixture&format=JSON";
    let mut requests = vec![];
    for body in [r#"{"code":1,"data":{}}"#, r#"{"code":1,"data":[]}"#] {
        for path in ["space/pcTopFor", "space/pick", "Space/seat"] {
            requests.push(ExpectedRequest::new(
                HttpMethod::Get,
                status,
                core::testing::sso_fixture_response(
                    200,
                    status,
                    include_bytes!("../../../fixtures/auth/userinfo-success.json").to_vec(),
                ),
            ));
            if requests.len() == 1 {
                let cas = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbooking.lib.buaa.edu.cn%2Fv4%2Flogin%2Fcas";
                let base = "https://booking.lib.buaa.edu.cn/v4/login/user";
                requests.push(ExpectedRequest::new(
                    HttpMethod::Get,
                    cas,
                    core::testing::HttpResponse::new(
                        302,
                        "https://booking.lib.buaa.edu.cn/v4/login/cas?cas=synthetic",
                        vec![],
                    ),
                ));
                requests.push(ExpectedRequest::new(
                    HttpMethod::Post,
                    base,
                    core::testing::HttpResponse::new(
                        200,
                        base,
                        br#"{"code":0,"data":{"member":{"token":"synthetic"}}}"#.to_vec(),
                    ),
                ));
            }
            let url = format!("https://booking.lib.buaa.edu.cn/v4/{path}");
            requests.push(ExpectedRequest::new(
                HttpMethod::Post,
                &url,
                core::testing::HttpResponse::new(200, &url, body.as_bytes().to_vec()),
            ));
        }
    }
    MockTransport::with_sso_checks(requests)
}
