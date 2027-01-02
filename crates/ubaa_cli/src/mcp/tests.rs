use super::*;
use crate::vault::Vault;
use serde_json::json;
use tokio::io::{AsyncBufReadExt, AsyncWriteExt, BufReader, DuplexStream};
use ubaa_test_support::test_temp_dir;

async fn request(io: &mut BufReader<DuplexStream>, method: &str, params: Value) -> Value {
    let line = json!({"jsonrpc":"2.0","id":1,"method":method,"params":params});
    io.write_all(format!("{line}\n").as_bytes()).await.unwrap();
    let mut reply = String::new();
    io.read_line(&mut reply).await.unwrap();
    serde_json::from_str::<Value>(&reply).unwrap()["result"].take()
}

#[tokio::test]
async fn 未登录可查询状态并区分参数和认证错误() {
    let root = test_temp_dir("mcp_ops").unwrap();
    let vault = Vault::memory(root.join("vault")).unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    let context = OperationContext::with_factory(session, |_| panic!("未登录时不应构造网络客户端"));
    let server = Server {
        root: None,
        context: OnceCell::new_with(Some(context)),
    };
    let (mut io, handle) = connect(server).await;
    let status = request(&mut io, "tools/call", json!({"name":"ubaa_auth_status"})).await;
    assert_eq!(
        status["structuredContent"],
        json!({"data":{"logged_in":false}})
    );
    let schema = (ops::find_by_id("auth.status").unwrap().output_schema)();
    assert!(
        jsonschema::validator_for(&schema)
            .unwrap()
            .is_valid(&status["structuredContent"])
    );
    for (name, args, expected) in [
        ("ubaa_user_show", json!({}), "auth_required"),
        (
            "ubaa_auth_login",
            json!({"password":"synthetic-only"}),
            "invalid_params",
        ),
        (
            "ubaa_auth_interactive_submit",
            json!({"session_id":"missing","password":"synthetic-only","answers":[]}),
            "invalid_params",
        ),
        (
            "ubaa_auth_reauth_ibuaa",
            json!({"username":"fixture-a","password":"synthetic-only"}),
            "invalid_params",
        ),
        (
            "ubaa_auth_login",
            json!({"remember_password":true,"auto_login":true,"captcha_in_chat":true}),
            "invalid_params",
        ),
        (
            "ubaa_auth_interactive_cancel",
            json!({"session_id":"missing"}),
            "invalid_params",
        ),
        ("ubaa_auth_login", json!({}), "auth_required"),
        ("ubaa_auth_reauth_ibuaa", json!({}), "auth_required"),
        ("ubaa_auth_login", json!({"local":true}), "invalid_params"),
        (
            "ubaa_auth_login",
            json!({"for_operation":"ubaa_bykc_select"}),
            "invalid_params",
        ),
    ] {
        let error = request(&mut io, "tools/call", json!({"name":name,"arguments":args})).await;
        assert_eq!(error["isError"], true);
        assert_eq!(error["structuredContent"]["code"], expected);
        assert!(!error.to_string().contains("synthetic-only"));
        if expected == "auth_required" && name.starts_with("ubaa_auth_") {
            assert!(
                error["structuredContent"]["message"]
                    .as_str()
                    .unwrap()
                    .contains("ubaa-cli auth login")
            );
        }
    }
    drop(io);
    handle.await.unwrap();
}

async fn connect(server: Server) -> (BufReader<DuplexStream>, tokio::task::JoinHandle<()>) {
    let (client, transport) = tokio::io::duplex(16384);
    let handle = tokio::spawn(async move {
        server
            .serve(transport)
            .await
            .unwrap()
            .waiting()
            .await
            .unwrap();
    });
    let mut io = BufReader::new(client);
    let init = request(
        &mut io,
        "initialize",
        json!({
            "protocolVersion":"2025-11-25", "capabilities":{},
            "clientInfo":{"name":"fixture","version":"1"}
        }),
    )
    .await;
    assert!(init["capabilities"]["tools"].is_object());
    io.write_all(b"{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}\n")
        .await
        .unwrap();

    (io, handle)
}

fn count(cmd: &clap::Command) -> usize {
    if cmd.has_subcommands() {
        cmd.get_subcommands().map(count).sum()
    } else {
        1
    }
}

#[tokio::test]
async fn 操作目录与命令路径和工具列表及架构完全一致() {
    let (mut io, handle) = connect(Server {
        root: None,
        context: OnceCell::new(),
    })
    .await;
    let list = request(&mut io, "tools/list", json!({})).await;
    drop(io);
    handle.await.unwrap();
    let tools = list["tools"].as_array().unwrap();
    let document = crate::tests::schema(&[]).await;
    let entries = document["operations"].as_array().unwrap();
    let cli = crate::command::cli();
    cli.clone().debug_assert();
    assert_eq!(count(&cli), ops::catalog().len() + 2);
    assert_eq!(entries.len(), ops::catalog().len());
    assert_eq!(tools.len(), ops::mcp_catalog().len());
    let mut names = std::collections::HashSet::new();
    let mut paths = std::collections::HashSet::new();
    for spec in ops::catalog() {
        assert!(paths.insert(spec.cli_path));
        let cmd = spec
            .cli_path
            .iter()
            .fold(&cli, |cmd, name| cmd.find_subcommand(*name).unwrap());
        assert_eq!(cmd.get_about().unwrap().to_string(), spec.summary);
        let entry = entries.iter().find(|e| e["id"] == spec.id).unwrap();
        assert_eq!(entry["cli_path"], json!(spec.cli_path));
        assert_eq!(entry["mcp_name"], spec.mcp_name);
        assert_eq!(entry["input_schema"], (spec.input_schema)());
        assert_eq!(entry["output_schema"], (spec.output_schema)());
        if let Some(props) = entry["input_schema"]["properties"].as_object() {
            for key in props.keys() {
                let long = key.replace('_', "-");
                assert!(
                    cmd.get_arguments().any(|a| a.get_long() == Some(&long)),
                    "{} --{long}",
                    spec.id
                );
            }
        }
        assert_eq!(
            spec.kind.allows_read_recovery(),
            spec.recovery_target.is_some(),
            "{}",
            spec.id
        );
    }
    for spec in ops::mcp_catalog() {
        assert!(names.insert(spec.mcp_name));
        let tool = tools.iter().find(|t| t["name"] == spec.mcp_name).unwrap();
        assert_eq!(tool["inputSchema"], (spec.input_schema)());
        assert_eq!(tool["outputSchema"], (spec.output_schema)());
        assert!(!spec.id.starts_with("auth.interactive."));
        if spec.id.starts_with("auth.") {
            let props = &tool["inputSchema"]["properties"];
            for key in [
                "password",
                "username",
                "window",
                "local",
                "answers",
                "use_saved",
                "clear_previous",
                "remember_password",
                "auto_login",
                "captcha_in_chat",
            ] {
                assert!(props.get(key).is_none(), "{} {key}", spec.id);
            }
        }
    }
    let annotations =
        |name: &str| &tools.iter().find(|t| t["name"] == name).unwrap()["annotations"];
    assert_eq!(annotations("ubaa_auth_login")["destructiveHint"], true);
    assert_eq!(annotations("ubaa_cache_usage")["openWorldHint"], false);
    for name in [
        "ubaa_schedule_import",
        "ubaa_mail_attachment_download",
        "ubaa_recording_export_notes",
        "ubaa_bhpan_download",
    ] {
        assert_eq!(annotations(name)["readOnlyHint"], false, "{name}");
    }
    assert_eq!(annotations("ubaa_user_show")["readOnlyHint"], true);
}

#[test]
fn 部分错误保留完整结构并标记工具失败() {
    use ubaa_core::facade::{
        MailSendOutcome, MailSendStatus, MailTrashOutcome, MailTrashStatus, UbaaError,
    };
    for data in [
        json!(MailSendOutcome {
            status: MailSendStatus::OutcomeUnknown,
            message_id: "fixture".into()
        }),
        json!(MailTrashOutcome {
            status: MailTrashStatus::PartialOrUnknown
        }),
    ] {
        let mut result = ops::OpSuccess::new(data);
        result.partial_error = Some(UbaaError::outcome_unknown("合成结果").into());
        let reply = json!(tool_result(&result));
        assert_eq!(reply["isError"], true);
        assert_eq!(reply["structuredContent"], json!(result));
    }
}
