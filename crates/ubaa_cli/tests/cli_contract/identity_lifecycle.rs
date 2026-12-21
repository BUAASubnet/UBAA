#[cfg(test)]
mod tests {
    use crate::common::{FakeRoutedBackend, assert_cli_schema, route_resolution};
    use async_trait::async_trait;
    use std::sync::{Arc, Mutex};
    use ubaa_cli::command::{
        CommandBackend, CommandControl, RoutedCliBackend, parse, prepare_input,
        runtime::execute_school_command,
    };
    use ubaa_core::facade::{
        ConnectionMode, ErrorCode, ErrorKind, NetworkState, RoutePolicy, RoutedError,
        SharedAccountGuard, UbaaError,
    };
    use ubaa_core::facade::{DualLoginInput, SecretValue, UbaaClient};
    use ubaa_test_support::{
        FileSessionStore, HttpRequest, HttpResponse, HttpTransport, from_webvpn_url,
    };

    #[derive(Clone)]
    struct 合成传输 {
        mode: Arc<Mutex<Option<&'static str>>>,
        checks: Arc<Mutex<Vec<ConnectionMode>>>,
        cancel: Arc<Mutex<Option<CommandControl>>>,
    }
    struct 禁止探测;
    impl ubaa_test_support::GatewayProbe for 禁止探测 {
        fn probe(&self, _: std::time::Duration) -> ubaa_core::facade::NetworkState {
            panic!("固定路线不得调用真实探测");
        }
    }
    #[async_trait]
    impl HttpTransport for 合成传输 {
        async fn execute(&self, req: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&req) {
                return Ok(response);
            }
            let url = from_webvpn_url(&req.url).unwrap_or_else(|_| req.url.clone());
            let mode = *self.mode.lock().unwrap();
            if url.contains("/captcha?") {
                return Ok(ubaa_core::facade::testing::sso_fixture_response(
                    200,
                    req.url,
                    vec![
                        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2,
                        0, 0, 0, 1, 8, 6, 0, 0, 0, 244, 34, 127, 138, 0, 0, 0, 14, 73, 68, 65, 84,
                        120, 156, 99, 16, 12, 158, 250, 31, 132, 1, 14, 181, 3, 241, 180, 57, 214,
                        207, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
                    ],
                ));
            }
            if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
                if mode == Some("challenge") {
                    return Ok(ubaa_core::facade::testing::sso_fixture_response(200, req.url, br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec()));
                }
                if mode == Some("failure") {
                    return Ok(ubaa_core::facade::testing::sso_fixture_response(
                        503,
                        req.url,
                        Vec::new(),
                    ));
                }
                return Ok(ubaa_core::facade::testing::sso_fixture_response(
                    302,
                    req.url,
                    Vec::new(),
                ));
            }
            if url.contains("/serviceValidate?") || url.contains("/api/uc/userinfo") {
                if url.contains("/serviceValidate?") {
                    self.checks.lock().unwrap().push(if url == req.url {
                        ConnectionMode::Direct
                    } else {
                        ConnectionMode::WebVpn
                    });
                    let cancel = self.cancel.lock().unwrap().take();
                    if let Some(control) = cancel {
                        control.cancel();
                        return std::future::pending().await;
                    }
                }
                return Ok(match *self.mode.lock().unwrap() {
                    Some("transient") => ubaa_core::facade::testing::sso_fixture_response(503, req.url, Vec::new()),
                    Some(id) => ubaa_core::facade::testing::sso_fixture_response(200, req.url, serde_json::to_vec(&serde_json::json!({"code":0,"data":{"schoolid":id,"username":id,"name":"合成账号"}})).unwrap()),
                    None => ubaa_core::facade::testing::sso_fixture_response(401, req.url, Vec::new()),
                });
            }
            if url.contains("/api/login")
                || url.contains("/wengine-vpn/cookie")
                || url.ends_with("/logout")
            {
                return Ok(ubaa_core::facade::testing::sso_fixture_response(
                    200,
                    req.url,
                    Vec::new(),
                ));
            }
            panic!("合成传输收到未登记路径");
        }
    }
    async fn 客户端() -> (ubaa_test_support::TestTempDir, UbaaClient, 合成传输) {
        let temp = ubaa_test_support::test_temp_dir("ubaa_cli_command_identity").unwrap();
        let root = temp.path();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(root, std::fs::Permissions::from_mode(0o700)).unwrap();
        }
        let transport = 合成传输 {
            mode: Arc::new(Mutex::new(Some("fixture-a"))),
            checks: Arc::default(),
            cancel: Arc::default(),
        };
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            FileSessionStore::new(root).unwrap(),
            Some(ubaa_core::facade::ConnectionMode::Direct),
            禁止探测,
        )
        .unwrap();
        let result = client
            .login(DualLoginInput {
                username: "fixture-a".into(),
                password: SecretValue::new("synthetic-only"),
            })
            .await
            .unwrap();
        assert_eq!(
            result.readiness,
            ubaa_core::facade::LoginReadiness::AllReady
        );
        transport.checks.lock().unwrap().clear();
        (temp, client, transport)
    }
    #[tokio::test]
    async fn 生产后端沿用执行路线账号和原客户端关闭状态() {
        use ubaa_core::facade::with_command_route_owner;
        let (_temp, client, _transport) = 客户端().await;
        let control = CommandControl::default();
        let transfer = Mutex::new(None);
        let mut backend = CommandBackend::new(&client, &control, &transfer);
        let profile = with_command_route_owner("fixture-a".into(), backend.get_user_info())
            .await
            .unwrap();
        assert_eq!(profile.resolution.mode, ConnectionMode::Direct);
        assert_eq!(profile.data.username.as_deref(), Some("fixture-a"));
        let mismatch = with_command_route_owner("fixture-b".into(), backend.get_user_info())
            .await
            .unwrap_err();
        assert_eq!(mismatch.error.code, ErrorCode::AuthenticationRequired);
        assert!(mismatch.resolution.is_some());
        assert_eq!(
            ubaa_core::facade::ReadFailure::classify(&mismatch),
            None,
            "异身份不能触发主会话恢复"
        );
        client.close_control().close();
        let closed = backend.get_user_info().await.unwrap_err();
        assert!(closed.error.is_client_closed());
        assert!(transfer.lock().unwrap().is_none());
    }

    #[tokio::test]
    async fn 交互式换号必须撤销旧能力() {
        let (_temp, client, transport) = 客户端().await;
        let old = client.take_verified_login_identity().unwrap();
        *transport.mode.lock().unwrap() = Some("fixture-b");
        let prepared = client
            .prepare_interactive_login("fixture-b".into())
            .await
            .unwrap();
        assert!(
            prepared
                .routes
                .iter()
                .all(|r| r.state == ubaa_core::facade::InteractiveRouteState::Ready)
        );
        assert!(
            client.validate_login_identity(&old).is_err(),
            "交互式换号成功后，A 的票据仍可核实"
        );
    }
    #[tokio::test]
    async fn 交互式换号不得取出旧身份() {
        let (_temp, client, transport) = 客户端().await;
        *transport.mode.lock().unwrap() = Some("fixture-b");
        client
            .prepare_interactive_login("fixture-b".into())
            .await
            .unwrap();
        assert!(
            client.take_verified_login_identity().is_err(),
            "交互式登录后仍可取出普通旧登录 A 的能力"
        );
    }
    #[tokio::test]
    async fn 准备失败与等待验证码均撤销已取出和未取出的旧能力() {
        for mode in ["failure", "challenge"] {
            for taken in [false, true] {
                let (_temp, client, transport) = 客户端().await;
                let old = taken.then(|| client.take_verified_login_identity().unwrap());
                *transport.mode.lock().unwrap() = Some(mode);
                let prepared = client
                    .prepare_interactive_login("fixture-b".into())
                    .await
                    .unwrap();
                let expected = if mode == "challenge" {
                    ubaa_core::facade::InteractiveRouteState::CaptchaRequired
                } else {
                    ubaa_core::facade::InteractiveRouteState::Failed
                };
                assert!(prepared.routes.iter().all(|r| r.state == expected));
                assert!(client.take_verified_login_identity().is_err());
                if let Some(old) = old {
                    assert!(client.validate_login_identity(&old).is_err());
                }
                if mode == "challenge" {
                    assert!(prepared.login.is_active());
                    assert!(
                        client
                            .refresh_interactive_captcha(
                                &prepared.login,
                                ubaa_core::facade::ConnectionMode::Direct
                            )
                            .await
                            .is_ok()
                    );
                }
            }
        }
    }
    #[tokio::test]
    async fn 普通活动刷新与临时错误保留同身份能力() {
        for taken in [false, true] {
            let (_temp, client, transport) = 客户端().await;
            let old = taken.then(|| client.take_verified_login_identity().unwrap());
            client
                .recover_required_session(ubaa_core::facade::ReadonlyFeature::Schedule)
                .await
                .unwrap();
            *transport.mode.lock().unwrap() = Some("transient");
            assert!(
                client
                    .recover_required_session(ubaa_core::facade::ReadonlyFeature::Schedule)
                    .await
                    .is_err()
            );
            assert_eq!(client.active_routes().len(), 2);
            let token = old.unwrap_or_else(|| client.take_verified_login_identity().unwrap());
            assert!(client.validate_login_identity(&token).is_ok());
        }
    }
    #[tokio::test]
    async fn 资料读取确认失效也撤销未取出的能力() {
        let (_temp, client, transport) = 客户端().await;
        *transport.mode.lock().unwrap() = None;
        assert!(client.get_user_info().await.is_err());
        assert!(client.take_verified_login_identity().is_err());
    }
    #[tokio::test]
    async fn 单路线恢复确认失效必须撤销旧能力() {
        let (_temp, client, transport) = 客户端().await;
        let old = client.take_verified_login_identity().unwrap();
        *transport.mode.lock().unwrap() = None;
        assert!(
            client
                .recover_required_session(ubaa_core::facade::ReadonlyFeature::Schedule)
                .await
                .is_err()
        );
        assert!(
            client.validate_login_identity(&old).is_err(),
            "确认认证失效后，旧票据仍可核实"
        );
    }

    fn 认证过期() -> RoutedError {
        RoutedError {
            error: UbaaError::new(
                ErrorCode::AuthenticationRequired,
                ErrorKind::Authentication,
                false,
                "合成会话已过期",
            ),
            resolution: Some(route_resolution(
                RoutePolicy::Direct,
                NetworkState::Unknown,
                ConnectionMode::Direct,
            )),
        }
    }

    fn 共享版本变化() -> RoutedError {
        let root = ubaa_test_support::test_temp_dir("ubaa_cli_command_conflict").unwrap();
        let guard = SharedAccountGuard::new(&root, 1).unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:2"),
        ] {
            std::fs::write(root.join(name), value).unwrap();
        }
        let error = guard.check().unwrap_err();
        assert!(error.is_shared_account_conflict());
        RoutedError {
            error,
            resolution: None,
        }
    }

    async fn 执行命令(
        client: &UbaaClient,
        backend: &mut FakeRoutedBackend,
        control: &CommandControl,
        args: &[&str],
    ) -> (i32, serde_json::Value) {
        let plan = parse(
            ["ubaa-cli", "--json"]
                .into_iter()
                .chain(args.iter().copied()),
        )
        .unwrap();
        let input = prepare_input(plan, &mut std::io::empty(), control).unwrap();
        let result = execute_school_command(&input, backend, client, control).await;
        let mut out = Vec::new();
        let code = result.render(control, &mut out, &mut Vec::new());
        let value = serde_json::from_slice(&out).unwrap();
        assert_cli_schema(&value);
        (code, value)
    }

    const 学期查询: &[&str] = &["schedule", "terms"];

    async fn 命令客户端(
        permit: bool,
    ) -> (ubaa_test_support::TestTempDir, UbaaClient, 合成传输) {
        let (root, client, transport) = 客户端().await;
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            std::fs::write(root.join(name), value).unwrap();
        }
        let guard = ubaa_core::facade::SharedAccountGuard::capture(&root, 1, permit).unwrap();
        client
            .activate_shared_account(&guard, Some("fixture-a".into()))
            .unwrap();
        (root, client, transport)
    }

    #[tokio::test]
    async fn 共享运行时禁止无恢复许可的只读命令补跑() {
        let (_temp, client, transport) = 命令客户端(false).await;
        let mut backend = FakeRoutedBackend {
            schedule_errors: [认证过期()].into(),
            ..Default::default()
        };
        let (code, _) = 执行命令(&client, &mut backend, &CommandControl::default(), 学期查询).await;
        assert_eq!(backend.schedule_calls, 1);
        assert!(transport.checks.lock().unwrap().is_empty());
        assert_eq!(code, 3);
    }

    #[tokio::test]
    async fn 只读恢复后只交付补跑结果() {
        let (_temp, client, transport) = 命令客户端(true).await;
        let mut backend = FakeRoutedBackend {
            schedule_errors: [认证过期()].into(),
            ..Default::default()
        };
        let (code, value) =
            执行命令(&client, &mut backend, &CommandControl::default(), 学期查询).await;
        assert_eq!(backend.schedule_calls, 2);
        assert_eq!(*transport.checks.lock().unwrap(), [ConnectionMode::Direct]);
        assert_eq!(code, 0);
        assert_eq!(value["ok"], true);
    }

    #[tokio::test]
    async fn 只读跨进程更新与认证过期共用一次补跑() {
        use ConnectionMode::{Direct, WebVpn};
        for (first, checks) in [
            (认证过期(), vec![Direct]),
            (共享版本变化(), vec![Direct, WebVpn]),
        ] {
            let (_temp, client, transport) = 命令客户端(true).await;
            let mut backend = FakeRoutedBackend {
                schedule_errors: [first, 认证过期()].into(),
                ..Default::default()
            };
            let (code, value) =
                执行命令(&client, &mut backend, &CommandControl::default(), 学期查询).await;
            assert_eq!(backend.schedule_calls, 2);
            assert_eq!(*transport.checks.lock().unwrap(), checks);
            assert_eq!(code, 3);
            assert_eq!(value["error"]["code"], "authentication_required");
        }
    }

    #[tokio::test]
    async fn 只读未确定路线的认证错误和网络错误不触发恢复() {
        let (_temp, client, transport) = 命令客户端(true).await;
        let unresolved = RoutedError {
            resolution: None,
            ..认证过期()
        };
        let network = RoutedError {
            error: UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "合成网络错误",
            ),
            ..认证过期()
        };
        for error in [unresolved, network] {
            let mut backend = FakeRoutedBackend {
                schedule_errors: [error].into(),
                ..Default::default()
            };
            let (_, value) =
                执行命令(&client, &mut backend, &CommandControl::default(), 学期查询).await;
            assert_eq!(backend.schedule_calls, 1);
            assert!(transport.checks.lock().unwrap().is_empty());
            assert_eq!(value["ok"], false);
        }
    }

    #[tokio::test]
    async fn 只读恢复失败保留首次错误和路线() {
        let (_temp, client, transport) = 命令客户端(true).await;
        *transport.mode.lock().unwrap() = Some("transient");
        let mut backend = FakeRoutedBackend {
            schedule_errors: [认证过期()].into(),
            ..Default::default()
        };
        let (code, value) =
            执行命令(&client, &mut backend, &CommandControl::default(), 学期查询).await;
        assert_eq!(backend.schedule_calls, 1);
        assert!(!transport.checks.lock().unwrap().is_empty());
        assert_eq!(code, 3);
        assert_eq!(value["error"]["code"], "authentication_required");
        assert_eq!(value["meta"]["resolvedRoute"], "direct");
    }

    #[tokio::test]
    async fn 只读恢复中取消会丢弃等待且不补跑() {
        let (_temp, client, transport) = 命令客户端(true).await;
        let control = CommandControl::default();
        *transport.cancel.lock().unwrap() = Some(control.clone());
        let mut backend = FakeRoutedBackend {
            schedule_errors: [认证过期()].into(),
            ..Default::default()
        };
        let (code, value) = tokio::time::timeout(
            std::time::Duration::from_secs(5),
            执行命令(&client, &mut backend, &control, 学期查询),
        )
        .await
        .unwrap();
        assert_eq!(code, 7);
        assert_eq!(value["error"]["code"], "internal_error");
        assert_eq!(backend.schedule_calls, 1);
    }

    #[tokio::test]
    async fn 学校写入遇到认证过期或共享冲突均不恢复不重放() {
        let (_temp, client, transport) = 命令客户端(true).await;
        for failure in [认证过期(), 共享版本变化()] {
            let mut backend = FakeRoutedBackend {
                libbook_cancel_error: Some(failure.error),
                ..Default::default()
            };
            let (_, value) = 执行命令(
                &client,
                &mut backend,
                &CommandControl::default(),
                &[
                    "libbook",
                    "cancel",
                    "--booking-id",
                    "booking-safe",
                    "--confirm-write",
                ],
            )
            .await;
            assert_eq!(backend.libbook_cancel_calls, 1);
            assert!(transport.checks.lock().unwrap().is_empty());
            assert_eq!(value["ok"], false);
        }
    }
}
