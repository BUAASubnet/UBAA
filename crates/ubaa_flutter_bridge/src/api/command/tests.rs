use super::*;

#[test]
fn 锁污染后仍能查询进度取消并读取结果() {
    fn poison<T>(lock: &Mutex<T>) {
        assert!(
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let _guard = lock.lock().unwrap();
                panic!("合成锁污染");
            }))
            .is_err()
        );
    }

    let command = BridgeCommand::parse(["ubaa-cli", "--help"].map(str::to_owned).to_vec(), 120_000);
    let transfer = core::bhpan::BhpanTransfer::new();
    *command.transfer.lock().unwrap() = Some(transfer.clone());
    poison(&command.transfer);
    poison(&command.early);
    assert!(command.transfer_progress_line().is_some());
    command.cancel();
    assert_eq!(
        transfer.progress().phase,
        core::BhpanTransferPhase::Cancelled
    );

    let result = command.early_result().expect("应保留未读取的结果");
    assert!(command.early_result().is_none());
    poison(&result.body);
    assert!(!result.authentication_succeeded());
    let recovered = result.registration_failed();
    assert!(matches!(
        recovered.body.lock().unwrap().as_ref(),
        Some(Body::Parse(_))
    ));
}
#[test]
fn 配置路径为文件时在请求密码前拒绝() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_command_input").unwrap();
    let file = root.join(uuid::Uuid::new_v4().to_string());
    std::fs::write(&file, "合成普通文件").unwrap();
    let command = BridgeCommand::parse(
        vec![
            "ubaa-cli".into(),
            "--config-dir".into(),
            file.to_string_lossy().into(),
            "auth".into(),
            "login".into(),
            "--username".into(),
            "synthetic".into(),
        ],
        120_000,
    );
    let input = command.input_request(vec![], false).unwrap();
    assert_eq!(
        input.kind,
        BridgeCommandInputKind::Ready,
        "无法使用的配置目录不得触发密码输入"
    );
    assert!(command.early_result().is_some());
    std::fs::remove_file(file).unwrap();
}
#[test]
fn 无效用户名立即拒绝且不再请求密码() {
    for input in [vec![0xff, b'\n'], b" \n".to_vec(), b"\n".to_vec()] {
        let command = BridgeCommand::parse(
            [
                "ubaa-cli",
                "--json",
                "auth",
                "login",
                "--username-stdin",
                "--password-stdin",
            ]
            .into_iter()
            .map(str::to_owned)
            .collect(),
            120_000,
        );
        assert_eq!(
            command.input_request(input, false).unwrap().kind,
            BridgeCommandInputKind::Ready
        );
        assert!(command.early_result().is_some());
    }
}

#[tokio::test]
async fn 无效登录参数在材料初始化前形成最终错误() {
    for args in [
        vec![
            "ubaa-cli",
            "--json",
            "auth",
            "login",
            "--username",
            "",
            "--password-stdin",
        ],
        vec![
            "ubaa-cli",
            "--json",
            "auth",
            "login",
            "--username",
            "synthetic",
        ],
        vec!["ubaa-cli", "--json", "auth", "login", "--password-stdin"],
        vec![
            "ubaa-cli",
            "auth",
            "login",
            "--username",
            "synthetic",
            "--username-stdin",
        ],
    ] {
        let command = BridgeCommand::parse(args.into_iter().map(str::to_owned).collect(), 120_000);
        assert_eq!(
            command.input_request(vec![], false).unwrap().kind,
            BridgeCommandInputKind::Ready
        );
        command.prepare(vec![]).await;
        assert!(
            command.early_result().is_some(),
            "参数错误不得等到建立材料或客户端后处理"
        );
    }
}

#[tokio::test]
async fn 无效本机参数与输入在打开材料前拒绝() {
    for (arguments, input) in [
        (
            vec![
                "agenda",
                "delete",
                "--id",
                "11111111-1111-4111-8111-111111111111",
                "--scope",
                "this",
                "--confirm-local-write",
            ],
            "",
        ),
        (
            vec![
                "agenda",
                "complete",
                "--id",
                "11111111-1111-4111-8111-111111111111",
                "--at",
                "not-time",
                "--confirm-local-write",
            ],
            "",
        ),
        (
            vec![
                "agenda",
                "list",
                "--from",
                "2026-12-02",
                "--to",
                "2026-12-01",
            ],
            "",
        ),
        (
            vec!["agenda", "create", "--input", "-", "--confirm-local-write"],
            "{invalid",
        ),
    ] {
        let command = BridgeCommand::parse(
            [vec!["ubaa-cli", "--json"], arguments]
                .concat()
                .into_iter()
                .map(str::to_owned)
                .collect(),
            120_000,
        );
        command.prepare(input.as_bytes().to_vec()).await;
        assert!(
            command.early_result().is_some(),
            "本机无效输入不能触发材料初始化"
        );
    }
}

#[tokio::test]
async fn 写入结果在交付前到期时返回超时并停止交付() {
    let prepared = command::prepare_input(
        command::parse([
            "ubaa-cli",
            "--json",
            "bykc",
            "select",
            "--course-id",
            "42",
            "--confirm-write",
        ])
        .unwrap(),
        &mut Cursor::new([]),
        &command::CommandControl::default(),
    )
    .unwrap();
    let result = BridgeCommandResult {
        body: Arc::new(Mutex::new(Some(Body::Result(
            command::runtime::preflight_failure(
                &prepared,
                core::RoutedError {
                    error: UbaaError::new(
                        ErrorCode::PermissionDenied,
                        ErrorKind::Authentication,
                        false,
                        "合成拒绝结果",
                    ),
                    resolution: None,
                },
            )
            .into_result(),
        )))),
        control: command::CommandControl::new(Instant::now(), Duration::ZERO),
        scope: None,
    };
    let delivery = result.deliver().await;
    tokio::join!(
        async {
            while delivery.next_stdout().await.unwrap().is_some() {
                delivery.acknowledge_stdout().unwrap();
            }
        },
        async {
            while delivery.next_stderr().await.unwrap().is_some() {
                delivery.acknowledge_stderr().unwrap();
            }
        }
    );
    assert_eq!(delivery.finish().await, 5);
}

#[tokio::test]
async fn 密码与阳光请求在材料初始化前完整校验() {
    let root = ubaa_test_support::test_temp_dir("ubaa_flutter_bridge_command_input").unwrap();
    let missing_photo = root.join("missing.jpg");
    let missing_photo = missing_photo.to_str().unwrap();
    for (arguments, input) in [
        (
            vec![
                "auth",
                "login",
                "--username",
                "synthetic",
                "--password-stdin",
            ],
            vec![b'\n'],
        ),
        (
            vec![
                "auth",
                "login",
                "--username",
                "synthetic",
                "--password-stdin",
            ],
            vec![],
        ),
        (
            vec![
                "auth",
                "login",
                "--username",
                "synthetic",
                "--password-stdin",
            ],
            vec![0xff, b'\n'],
        ),
        (
            vec![
                "ygdk",
                "submit",
                "--classify-id",
                "1",
                "--item-id",
                "1",
                "--start-time",
                "bad-time",
                "--end-time",
                "bad-time",
                "--photo",
                missing_photo,
                "--confirm-write",
            ],
            vec![],
        ),
        (
            vec![
                "ygdk",
                "submit",
                "--classify-id",
                "1",
                "--item-id",
                "1",
                "--start-time",
                "2026-11-05 08:00",
                "--end-time",
                "2026-11-05 09:00",
                "--photo",
                missing_photo,
                "--confirm-write",
            ],
            vec![],
        ),
    ] {
        let command = BridgeCommand::parse(
            [vec!["ubaa-cli", "--json"], arguments]
                .concat()
                .into_iter()
                .map(str::to_owned)
                .collect(),
            120_000,
        );
        command.prepare(input).await;
        assert!(
            command.early_result().is_some(),
            "无效密码或阳光输入不能推进材料与账号状态"
        );
    }
}

#[tokio::test]
async fn 带缓存的图书馆命令列表区分异常形状与显式空数组() {
    use ubaa_command::RoutedCliBackend;
    use ubaa_test_support::{
        FileSessionStore, GatewayProbe, MockTransport, RouteConfig, SessionSnapshot, SessionStore,
    };

    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: Duration) -> core::NetworkState {
            panic!("固定路线不探测")
        }
    }

    let root = ubaa_test_support::test_temp_dir("command-libbook-list-shape").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save(&SessionSnapshot {
            mode: core::ConnectionMode::Direct,
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1001,
        })
        .unwrap();
    let transport = libbook_list_shape_transport();
    let client = crate::api::client::BridgeClient::from_core_at(
        root.to_path_buf(),
        core::UbaaClient::with_routing(
            transport.clone(),
            MockTransport::new([]),
            store,
            RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
            NoProbe,
        )
        .unwrap(),
    );
    client
        .activate_account(
            "0123456789abcdef0123456789abcdef".into(),
            "fixture-user".into(),
            vec![8; 32],
        )
        .await
        .unwrap();
    let cache = client.local_cache().unwrap();
    let core = client.current_client().unwrap();
    let control = command::CommandControl::default();
    let transfer = Mutex::new(None);
    let mut backend = command::CommandBackend::new(&core, cache, &control, &transfer);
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
    client.dispose().await.unwrap();
    std::fs::remove_dir_all(root).unwrap();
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
                    include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec(),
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

#[tokio::test]
async fn 日程同步身份预检失败保留日程信封() {
    let root = ubaa_test_support::test_temp_dir("command-agenda-identity").unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let path = root.to_string_lossy().into_owned();
    let scope =
        crate::api::shared_account::BridgeSharedAccount::capture(path.clone(), 1, true).unwrap();
    let agenda = crate::api::agenda::BridgeAgendaStore::open(
        path.clone(),
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa".into(),
    )
    .await
    .unwrap();
    let client = crate::api::client::BridgeClient::open(path.clone()).unwrap();
    let command = BridgeCommand::parse(
        ["ubaa-cli", "--json", "agenda", "sync", "--pull"]
            .map(str::to_owned)
            .to_vec(),
        120_000,
    );
    command.prepare(vec![]).await;
    let result = command
        .execute_agenda_sync(&client, &agenda, &scope, path)
        .await
        .unwrap();
    assert!(matches!(
        lock_unpoisoned(&result.body).as_ref(),
        Some(Body::AgendaSync { json: true, .. })
    ));
    let delivery = result.deliver().await;
    let (bytes, ()) = tokio::join!(
        async {
            let mut bytes = Vec::new();
            while let Some(chunk) = delivery.next_stdout().await.unwrap() {
                bytes.extend(chunk);
                delivery.acknowledge_stdout().unwrap();
            }
            bytes
        },
        async {
            while delivery.next_stderr().await.unwrap().is_some() {
                delivery.acknowledge_stderr().unwrap();
            }
        },
    );
    assert_eq!(delivery.finish().await, 3);
    let value: serde_json::Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(value["schemaVersion"], 25);
    assert_eq!(
        value["meta"],
        serde_json::json!({"feature":"agenda","operation":"sync"})
    );
    assert!(value["data"].is_null());
    assert_eq!(value["error"]["code"], "authentication_required");
    client.dispose().await.unwrap();
    drop(agenda);
    std::fs::remove_dir_all(root).unwrap();
}
