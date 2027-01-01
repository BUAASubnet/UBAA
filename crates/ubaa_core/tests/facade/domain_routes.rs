use super::*;
use std::sync::Mutex;
use ubaa_core::facade::testing::{TestProbe, from_webvpn_url};
use ubaa_core::facade::{ErrorKind, UbaaError};

#[tokio::test]
async fn 校外名单直接选择网关且校园网和显式策略保持原选择() {
    for (policy, network, expected) in [
        (
            RoutePolicy::Auto,
            NetworkState::OffCampus,
            ConnectionMode::WebVpn,
        ),
        (
            RoutePolicy::Auto,
            NetworkState::Campus,
            ConnectionMode::Direct,
        ),
        (
            RoutePolicy::Auto,
            NetworkState::Unknown,
            ConnectionMode::Direct,
        ),
        (
            RoutePolicy::Direct,
            NetworkState::OffCampus,
            ConnectionMode::Direct,
        ),
        (
            RoutePolicy::WebVpn,
            NetworkState::Campus,
            ConnectionMode::WebVpn,
        ),
    ] {
        let root = ubaa_test_support::test_temp_dir("ubaa_core_facade_domain_routes").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let calls = Arc::new(AtomicUsize::new(0));
        let config = match policy {
            ubaa_core::facade::RoutePolicy::Direct => {
                Some(ubaa_core::facade::ConnectionMode::Direct)
            }
            ubaa_core::facade::RoutePolicy::WebVpn => {
                Some(ubaa_core::facade::ConnectionMode::WebVpn)
            }
            ubaa_core::facade::RoutePolicy::Auto => None,
        };
        let client = UbaaClient::with_routing(
            CountingTransport(calls.clone()),
            CountingTransport(calls.clone()),
            store,
            config,
            TestProbe::Fixed(network),
        )
        .unwrap();
        for feature in [
            ReadonlyFeature::Judge,
            ReadonlyFeature::Signin,
            ReadonlyFeature::Ihome,
            ReadonlyFeature::Finance,
        ] {
            let resolved = client.resolve_route_for_feature(feature).await;
            assert_eq!(
                resolved.mode, expected,
                "{policy:?}/{network:?}/{feature:?}"
            );
        }
        if policy == RoutePolicy::Auto {
            for feature in [
                ReadonlyFeature::Schedule,
                ReadonlyFeature::Spoc,
                ReadonlyFeature::Bykc,
                ReadonlyFeature::Portal,
            ] {
                assert_eq!(
                    client.resolve_route_for_feature(feature).await.mode,
                    ConnectionMode::Direct
                );
            }
        }
        assert_eq!(calls.load(Ordering::SeqCst), 0);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 名单域名缺少网关会话时直接请求恢复且不发送直连() {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_facade_domain_routes").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1000,
            }),
            None,
        ))
        .unwrap();
    let calls = Arc::new(AtomicUsize::new(0));
    let client = UbaaClient::with_routing(
        CountingTransport(calls.clone()),
        CountingTransport(calls.clone()),
        store,
        None,
        CountingProbe(Arc::default()),
    )
    .unwrap();
    for error in [
        client.signin_today().await.unwrap_err(),
        client
            .recover_required_session(ReadonlyFeature::Finance)
            .await
            .unwrap_err(),
    ] {
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
    }
    assert_eq!(calls.load(Ordering::SeqCst), 0);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[derive(Clone)]
struct DomainTransport {
    route: ConnectionMode,
    visits: Arc<Mutex<Vec<ConnectionMode>>>,
    direct_error: ErrorCode,
    vpn_error: Option<ErrorCode>,
}
#[async_trait]
impl HttpTransport for DomainTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let direct = from_webvpn_url(&request.url).unwrap();
        let url = url::Url::parse(&direct).unwrap();
        let mut response = HttpResponse::new(200, request.url, Vec::new());
        if url.path() == "/login" {
            response.status = 302;
            response.headers.insert("Location".into(),vec!["https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-domain-test".into()]);
        } else if url.path() == "/serviceValidate" {
            response.body =
                br#"{"user":"fixture-user","attributes":{"employeeNumber":["TEST-0001"]}}"#
                    .to_vec();
        } else {
            self.visits.lock().unwrap().push(self.route);
            if let Some(error) = if self.route == ConnectionMode::Direct {
                Some(self.direct_error)
            } else {
                self.vpn_error
            } {
                if matches!(error, ErrorCode::NetworkError | ErrorCode::Timeout) {
                    return Err(ubaa_core::facade::testing::zero_byte_connect_error(
                        "合成失败",
                    ));
                }
                return Err(UbaaError::new(error, ErrorKind::Upstream, true, "合成失败"));
            }
            response.body =
                include_bytes!("../../../../fixtures/readonly/campus/profile.json").to_vec();
        }
        Ok(response)
    }
}

#[tokio::test]
async fn 校外先直连且只在网络错误后回退并复用同域名记录() {
    for error in [
        ErrorCode::NetworkError,
        ErrorCode::Timeout,
        ErrorCode::UpstreamChanged,
        ErrorCode::ParseError,
        ErrorCode::PermissionDenied,
    ] {
        let root = test_root("domain-fallback");
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1000,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let visits = Arc::new(Mutex::new(Vec::new()));
        let transport = |route| DomainTransport {
            route,
            visits: visits.clone(),
            direct_error: error,
            vpn_error: None,
        };
        let client = UbaaClient::with_routing(
            transport(ConnectionMode::Direct),
            transport(ConnectionMode::WebVpn),
            store,
            None,
            CountingProbe(Arc::default()),
        )
        .unwrap();
        let first = client.portal_profile().await;
        if matches!(error, ErrorCode::NetworkError | ErrorCode::Timeout) {
            let read = first.unwrap();
            assert_eq!(
                read.resolution.diagnostic.initial_route,
                ConnectionMode::Direct
            );
            assert!(read.resolution.diagnostic.used_fallback);
            assert_eq!(
                *visits.lock().unwrap(),
                [ConnectionMode::Direct, ConnectionMode::WebVpn]
            );
            assert!(read.resolution.switched_fallback);
            let remembered = client.portal_profile().await.unwrap().resolution;
            assert!(remembered.diagnostic.used_fallback);
            assert!(!remembered.switched_fallback);
            assert!(!remembered.auth_recovered);
            assert_eq!(
                *visits.lock().unwrap(),
                [
                    ConnectionMode::Direct,
                    ConnectionMode::WebVpn,
                    ConnectionMode::WebVpn
                ]
            );
        } else {
            assert_eq!(first.unwrap_err().error.code, error);
            assert_eq!(*visits.lock().unwrap(), [ConnectionMode::Direct]);
        }
        let _ = std::fs::remove_dir_all(root);
    }
}

#[tokio::test]
async fn 已记录的网关路线网络失败后下次重新判断域名() {
    use ubaa_core::facade::testing::FnTransport;
    fn flip_vpn_transport(
        route: ConnectionMode,
        visits: Arc<Mutex<Vec<ConnectionMode>>>,
        vpn_ok: Arc<std::sync::atomic::AtomicBool>,
    ) -> impl HttpTransport + Clone {
        FnTransport(move |request: HttpRequest| {
            visits.lock().unwrap().push(route);
            match route {
                ConnectionMode::Direct => Err(ubaa_core::facade::testing::zero_byte_connect_error(
                    "synthetic",
                )),
                ConnectionMode::WebVpn => {
                    if vpn_ok.load(Ordering::SeqCst) {
                        Ok(HttpResponse::new(
                            200,
                            request.url,
                            r#"{"e":0,"d":{"info":{"identity":"本科生","depart":"示例学院","uid":"1","id":"23060001","name":"测试","username":"u"}}}"#.as_bytes().to_vec(),
                        ))
                    } else {
                        Err(UbaaError::new(
                            ErrorCode::NetworkError,
                            ErrorKind::Network,
                            true,
                            "synthetic",
                        ))
                    }
                }
            }
        })
    }
    let root = test_root("domain-vpn-failure");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: 1000,
        last_activity: 1000,
    };
    store
        .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
        .unwrap();
    let visits = Arc::new(Mutex::new(Vec::new()));
    let vpn_ok = Arc::new(std::sync::atomic::AtomicBool::new(true));
    let client = ubaa_core::facade::testing::with_routing_in_config_directory(
        flip_vpn_transport(ConnectionMode::Direct, visits.clone(), vpn_ok.clone()),
        flip_vpn_transport(ConnectionMode::WebVpn, visits.clone(), vpn_ok.clone()),
        &root,
        CountingProbe(Arc::default()),
    )
    .unwrap();
    // 首次 Direct 失败回退 WebVPN 成功，在内存中记住域名。
    client.portal_profile().await.unwrap();
    assert_eq!(
        *visits.lock().unwrap(),
        [ConnectionMode::Direct, ConnectionMode::WebVpn]
    );
    // WebVPN 失败后，内存域名记录失效，下次重新探测 Direct。
    vpn_ok.store(false, Ordering::SeqCst);
    visits.lock().unwrap().clear();
    client.portal_profile().await.unwrap_err();
    assert_eq!(*visits.lock().unwrap(), [ConnectionMode::WebVpn]);
    visits.lock().unwrap().clear();
    client.portal_profile().await.unwrap_err();
    assert_eq!(
        *visits.lock().unwrap(),
        [ConnectionMode::Direct, ConnectionMode::WebVpn]
    );
    assert!(!root.join("domain_routes.json").exists());
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 内存域名记录不写盘且重开重新直连_两路失败不记录() {
    for vpn_error in [
        None,
        Some(ErrorCode::NetworkError),
        Some(ErrorCode::AuthenticationRequired),
    ] {
        let root = test_root("domain-memory-only");
        let slot = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: 1000,
            last_activity: 1000,
        };
        EncryptedFileSessionStore::fixture(&root)
            .unwrap()
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let visits = Arc::new(Mutex::new(Vec::new()));
        let transport = |route| DomainTransport {
            route,
            visits: visits.clone(),
            direct_error: ErrorCode::NetworkError,
            vpn_error,
        };
        let open = || {
            ubaa_core::facade::testing::with_routing_in_config_directory(
                transport(ConnectionMode::Direct),
                transport(ConnectionMode::WebVpn),
                &root,
                CountingProbe(Arc::default()),
            )
            .unwrap()
        };
        let client = open();
        if vpn_error == Some(ErrorCode::AuthenticationRequired) {
            let failure = client.portal_profile().await.unwrap_err();
            let decision = failure.resolution.unwrap();
            assert!(decision.diagnostic.used_fallback);
            assert!(decision.switched_fallback);
            assert_eq!(decision.mode, ConnectionMode::WebVpn);
            assert_eq!(
                client
                    .resolve_route_for_feature(ReadonlyFeature::Portal)
                    .await
                    .mode,
                ConnectionMode::Direct
            );
            drop(client);
            std::fs::remove_dir_all(root).unwrap();
            continue;
        }
        assert_eq!(client.portal_profile().await.is_ok(), vpn_error.is_none());
        visits.lock().unwrap().clear();
        assert_eq!(client.portal_profile().await.is_ok(), vpn_error.is_none());
        assert_eq!(
            *visits.lock().unwrap(),
            if vpn_error.is_none() {
                vec![ConnectionMode::WebVpn]
            } else {
                vec![ConnectionMode::Direct, ConnectionMode::WebVpn]
            }
        );
        drop(client);
        assert!(!root.join("domain_routes.json").exists());
        visits.lock().unwrap().clear();
        let reopened = open();
        assert_eq!(reopened.portal_profile().await.is_ok(), vpn_error.is_none());
        assert_eq!(
            *visits.lock().unwrap(),
            [ConnectionMode::Direct, ConnectionMode::WebVpn]
        );
        assert!(!root.join("domain_routes.json").exists());
        let _ = std::fs::remove_dir_all(root);
    }
}

#[tokio::test]
async fn 校内单路线会话移到校外后恢复实际缺失的_webvpn() {
    let root = test_root("campus-transition");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1000,
            }),
            None,
        ))
        .unwrap();
    let visits = Arc::new(Mutex::new(Vec::new()));
    let transport = |route| DomainTransport {
        route,
        visits: visits.clone(),
        direct_error: ErrorCode::NetworkError,
        vpn_error: None,
    };
    let client = UbaaClient::with_routing(
        transport(ConnectionMode::Direct),
        transport(ConnectionMode::WebVpn),
        store,
        None,
        CountingProbe(Arc::default()),
    )
    .unwrap();
    // 会话仍有效，但业务直连已不可达，第一次回退缺少 WebVPN 会话。
    let failed = client.portal_profile().await.unwrap_err();
    assert_eq!(failed.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(failed.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(
        client
            .resolve_route_for_feature(ReadonlyFeature::Portal)
            .await
            .mode,
        ConnectionMode::Direct,
    );
    let recovery = client
        .recover_required_session(ReadonlyFeature::Portal)
        .await;
    assert!(
        recovery.is_err(),
        "不能把 Direct 验票成功当作 WebVPN 恢复成功"
    );
    let error = recovery.unwrap_err();
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(*visits.lock().unwrap(), [ConnectionMode::Direct]);
    assert!(!root.join("domain_routes.json").exists());
    let _ = std::fs::remove_dir_all(root);
}

#[derive(Clone)]
struct MovingNetwork(Arc<AtomicUsize>);
impl GatewayProbe for MovingNetwork {
    fn probe(&self, _: Duration) -> NetworkState {
        if self.0.load(Ordering::SeqCst) == 0 {
            NetworkState::Campus
        } else {
            NetworkState::OffCampus
        }
    }
}

#[tokio::test]
async fn 直连失败后重新检测并推翻尚未过期的校内判断() {
    let root = test_root("stale-campus-fallback");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: 1000,
        last_activity: 1000,
    };
    store
        .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
        .unwrap();
    let network = Arc::new(AtomicUsize::new(0));
    let visits = Arc::new(Mutex::new(vec![]));
    let transport = |route| DomainTransport {
        route,
        visits: visits.clone(),
        direct_error: ErrorCode::Timeout,
        vpn_error: None,
    };
    let client = UbaaClient::with_routing(
        transport(ConnectionMode::Direct),
        transport(ConnectionMode::WebVpn),
        store,
        None,
        MovingNetwork(network.clone()),
    )
    .unwrap();
    client.recover_connection_session().await.unwrap();
    network.store(1, Ordering::SeqCst);
    let read = client.portal_profile().await.unwrap();
    assert_eq!(read.resolution.mode, ConnectionMode::WebVpn);
    assert_eq!(
        *visits.lock().unwrap(),
        [ConnectionMode::Direct, ConnectionMode::WebVpn]
    );
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 网络恢复撤销校内探测缓存并保留显式路线() {
    for policy in [RoutePolicy::Auto, RoutePolicy::Direct, RoutePolicy::WebVpn] {
        let root = test_root("network-session");
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        store
            .save_routes(&RouteSessions::new(
                Some(RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1000,
                }),
                None,
            ))
            .unwrap();
        let network = Arc::new(AtomicUsize::new(0));
        let visits = Arc::new(Mutex::new(vec![]));
        let transport = |route| DomainTransport {
            route,
            visits: visits.clone(),
            direct_error: ErrorCode::NetworkError,
            vpn_error: None,
        };
        let config = match policy {
            ubaa_core::facade::RoutePolicy::Direct => {
                Some(ubaa_core::facade::ConnectionMode::Direct)
            }
            ubaa_core::facade::RoutePolicy::WebVpn => {
                Some(ubaa_core::facade::ConnectionMode::WebVpn)
            }
            ubaa_core::facade::RoutePolicy::Auto => None,
        };
        let client = UbaaClient::with_routing(
            transport(ConnectionMode::Direct),
            transport(ConnectionMode::WebVpn),
            store,
            config,
            MovingNetwork(network.clone()),
        )
        .unwrap();
        if policy != RoutePolicy::WebVpn {
            assert_eq!(
                client
                    .recover_connection_session()
                    .await
                    .unwrap()
                    .resolution
                    .mode,
                ConnectionMode::Direct
            );
        }
        network.store(1, Ordering::SeqCst);
        let recovered = client.recover_connection_session().await;
        if policy == RoutePolicy::Direct {
            assert_eq!(recovered.unwrap().resolution.mode, ConnectionMode::Direct);
        } else {
            let error = recovered.unwrap_err();
            assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
            assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
        }
        assert!(visits.lock().unwrap().is_empty(), "准备会话不读取业务网站");
        let _ = std::fs::remove_dir_all(root);
    }
}

#[tokio::test]
async fn unknown网络下直连回退缺失_webvpn后恢复解析到_webvpn() {
    let root = test_root("unknown-fallback-recovery");
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1000,
                last_activity: 1000,
            }),
            None,
        ))
        .unwrap();
    let visits = Arc::new(Mutex::new(Vec::new()));
    let transport = |route| DomainTransport {
        route,
        visits: visits.clone(),
        direct_error: ErrorCode::NetworkError,
        vpn_error: None,
    };
    let client = UbaaClient::with_routing(
        transport(ConnectionMode::Direct),
        transport(ConnectionMode::WebVpn),
        store,
        None,
        TestProbe::Fixed(ubaa_core::facade::NetworkState::Unknown),
    )
    .unwrap();
    let failed = client.portal_profile().await.unwrap_err();
    assert_eq!(failed.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(ubaa_core::facade::ReadFailure::classify(&failed), None);
    assert_eq!(failed.resolution.unwrap().mode, ConnectionMode::WebVpn);
    assert_eq!(
        client
            .resolve_route_for_feature(ReadonlyFeature::Portal)
            .await
            .mode,
        ConnectionMode::Direct,
    );
    let recovery = client
        .recover_required_session(ReadonlyFeature::Portal)
        .await;
    let error = recovery.expect_err("Unknown 网络下回退后仍需按 WebVPN 恢复，不能退回 Direct");
    assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(error.resolution.unwrap().mode, ConnectionMode::WebVpn);
    let _ = std::fs::remove_dir_all(root);
}
