use ubaa_command::{agenda::sync::AgendaSyncCommandResult, parse};
use ubaa_core::facade::UbaaError;

#[tokio::test]
async fn 固定webvpn首次创建通过同步服务输出未验证且不启用同步() {
    use ubaa_core::facade::{
        AgendaStore, AgendaSyncAction, AgendaSyncService, AgendaTime, NetworkState, RoutePolicy,
        SharedAccountGuard, UbaaClient,
        testing::{
            FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
        },
    };

    struct NeverNetwork;
    #[async_trait::async_trait]
    impl HttpTransport for NeverNetwork {
        async fn execute(&self, _: HttpRequest) -> Result<HttpResponse, UbaaError> {
            panic!("未验证的同步路线不得发送请求")
        }
    }
    struct NeverProbe;
    impl GatewayProbe for NeverProbe {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            panic!("固定路线不得探测")
        }
    }

    let root = ubaa_test_support::test_temp_dir("ubaa_command_agenda_sync").unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let owner = SharedAccountGuard::new(&root, 1).unwrap();
    let store =
        AgendaStore::open_shared(&root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", owner.clone()).unwrap();
    let mut config = RouteConfig::default();
    config.default = RoutePolicy::WebVpn;
    let client = UbaaClient::with_routing(
        NeverNetwork,
        NeverNetwork,
        FileSessionStore::new(&root).unwrap(),
        config,
        NeverProbe,
    )
    .unwrap();
    client.bind_shared_account(Some(owner));
    let plan = parse([
        "ubaa-cli",
        "--json",
        "agenda",
        "sync",
        "--create",
        "--confirm-write",
    ])
    .unwrap();
    plan.validate_local_arguments().unwrap();
    assert!(matches!(
        &plan.cli().command,
        ubaa_command::Command::Agenda(ubaa_command::AgendaArgs {
            command: ubaa_command::AgendaCommand::Sync {
                create: true,
                confirm_write: true,
                ..
            }
        })
    ));
    let scratch = root.join("scratch");
    let mut service = AgendaSyncService::new(store.clone(), scratch.clone());
    let result = service
        .run(
            &client,
            AgendaSyncAction::CreateConfirmed,
            AgendaTime::new(
                chrono::DateTime::parse_from_rfc3339("2026-11-05T00:00:00+08:00").unwrap(),
            ),
        )
        .await;
    let (mut out, mut err) = (vec![], vec![]);
    let exit = AgendaSyncCommandResult(result).render(
        true,
        &ubaa_command::CommandControl::default(),
        &mut out,
        &mut err,
    );
    let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
    assert!(!store.sync_enabled().unwrap());
    assert!(!scratch.exists());
    assert_schema(&value);
    assert_eq!(exit, 6);
    assert_eq!(value["ok"], false);
    assert_eq!(value["error"]["code"], "sync_unverified");
    assert_eq!(value["data"]["status"], "unverified");
    drop((service, store, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 日程同步保留结果未知状态并通过_schema() {
    use ubaa_core::facade::{AgendaSyncReport, AgendaSyncStatus};
    let (mut out, mut err) = (vec![], vec![]);
    let expired =
        ubaa_command::CommandControl::new(std::time::Instant::now(), std::time::Duration::ZERO);
    let exit = AgendaSyncCommandResult(Ok(AgendaSyncReport {
        status: AgendaSyncStatus::OutcomeUnknown,
        pending_count: 2,
        changed_count: 1,
    }))
    .render(true, &expired, &mut out, &mut err);
    let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
    assert_eq!(exit, 5);
    assert_eq!(value["ok"], false);
    assert_eq!(value["data"]["status"], "outcome_unknown");
    assert_eq!(value["data"]["pendingCount"], 2);
    assert_eq!(value["error"]["code"], "outcome_unknown");
    assert_schema(&value);
}

fn assert_schema(value: &serde_json::Value) {
    let schema =
        serde_json::from_str(include_str!("../../../docs/contracts/cli-json.schema.json")).unwrap();
    let validator = jsonschema::validator_for(&schema).unwrap();
    assert!(validator.is_valid(value), "{value}");
}

#[test]
fn 预检身份失败输出日程同步信封() {
    use ubaa_core::facade::{AgendaSyncError, ErrorCode, ErrorKind};
    let (mut out, mut err) = (vec![], vec![]);
    let result = AgendaSyncCommandResult(Err(AgendaSyncError::Remote(UbaaError::new(
        ErrorCode::PermissionDenied,
        ErrorKind::Authentication,
        false,
        "本机会话与已核实账号不一致",
    ))));
    let exit = result.render(
        true,
        &ubaa_command::CommandControl::default(),
        &mut out,
        &mut err,
    );
    let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
    assert_eq!(exit, 3);
    assert_eq!(value["error"]["code"], "permission_denied");
    assert_eq!(value["data"], serde_json::Value::Null);
    assert_eq!(value["meta"]["operation"], "sync");
    assert_schema(&value);
}
