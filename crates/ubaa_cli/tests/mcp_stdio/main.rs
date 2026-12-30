//! 仅此测试可执行文件构造合成账号，父进程始终通过真实管道访问子进程。
#[path = "../cli_contract/support.rs"]
mod common;
mod fixture;
use serde_json::{Value, json};
use std::{
    io::{BufRead, BufReader, Write},
    process::{ChildStdin, ChildStdout, Command, Stdio},
    time::Duration,
};

struct Peer {
    input: ChildStdin,
    output: BufReader<ChildStdout>,
    stateless: bool,
    id: u32,
}
impl Peer {
    fn send(&mut self, method: &str, mut params: Value) {
        self.id += 1;
        if self.stateless {
            params["_meta"] = json!({
                "io.modelcontextprotocol/protocolVersion":"2026-07-28",
                "io.modelcontextprotocol/clientInfo":{"name":"fixture","version":"1"},
                "io.modelcontextprotocol/clientCapabilities":{}
            });
        }
        writeln!(
            self.input,
            "{}",
            json!({"jsonrpc":"2.0","id":self.id,"method":method,"params":params})
        )
        .unwrap();
    }
    fn request(&mut self, method: &str, params: Value) -> Value {
        self.send(method, params);
        let mut line = String::new();
        assert!(
            self.output.read_line(&mut line).unwrap() > 0,
            "未收到协议响应"
        );
        assert!(!line.contains("synthetic-only"));
        let reply: Value = serde_json::from_str(&line).unwrap();
        assert_eq!(reply["jsonrpc"], "2.0");
        assert_eq!(reply["id"], self.id);
        reply
    }
    fn connect(&mut self) -> String {
        let reply = if self.stateless {
            self.request("server/discover", json!({}))
        } else {
            let init = self.request(
                "initialize",
                json!({
                    "protocolVersion":"2025-11-25", "capabilities":{},
                    "clientInfo":{"name":"fixture","version":"1"}
                }),
            );
            writeln!(
                self.input,
                "{}",
                json!({"jsonrpc":"2.0","method":"notifications/initialized"})
            )
            .unwrap();
            init
        };
        let result = &reply["result"];
        assert!(result["capabilities"]["tools"].is_object());
        let instructions = result["instructions"].as_str().unwrap();
        assert!(
            instructions.contains("Code Mode") && instructions.contains("structuredContent.data")
        );
        assert!(
            instructions.contains("ubaa-cli auth login") && !instructions.contains("session_id")
        );
        instructions.to_owned()
    }

    fn call(&mut self, name: &str, args: &Value) -> Value {
        let mut reply = self.request("tools/call", json!({"name":name,"arguments":args}));
        assert_ne!(reply["result"]["isError"], true, "{name}");
        let data = reply["result"]["structuredContent"].take();
        let op = ubaa_cli::ops::find_by_mcp_name(name).unwrap();
        jsonschema::validator_for(&(op.output_schema)())
            .unwrap()
            .validate(&data)
            .unwrap();
        data["data"].clone()
    }
    fn error(&mut self, name: &str, args: &Value, code: &str) -> Value {
        let mut reply = self.request("tools/call", json!({"name":name,"arguments":args}));
        assert_eq!(reply["result"]["isError"], true);
        let error = reply["result"]["structuredContent"].take();
        assert_eq!(error["code"], code);
        error
    }
    fn list(&mut self) {
        let reply = self.request("tools/list", json!({}));
        let tools = reply["result"]["tools"].as_array().unwrap();
        assert_eq!(tools.len(), ubaa_cli::ops::mcp_catalog().len());
        let schema = ubaa_cli::command::cli_json_schema();
        let mut names = std::collections::HashSet::new();
        for tool in tools {
            let name = tool["name"].as_str().unwrap();
            assert!(names.insert(name));
            assert!(!name.starts_with("ubaa_auth_interactive_"));
            let spec = ubaa_cli::ops::find_by_mcp_name(name).unwrap();
            let entry = schema["mcpOverrides"]
                .as_array()
                .unwrap()
                .iter()
                .chain(schema["operations"].as_array().unwrap())
                .find(|e| e["id"] == spec.id)
                .unwrap();
            assert_eq!(entry["mcp_name"], name);
            assert_eq!(entry["input_schema"], tool["inputSchema"], "{name}");
            assert_eq!(entry["output_schema"], tool["outputSchema"], "{name}");
            let flags = &tool["annotations"];
            assert_eq!(flags["readOnlyHint"], spec.read_only_hint());
            assert_eq!(flags["destructiveHint"], spec.destructive);
            assert_eq!(flags["openWorldHint"], spec.kind.is_open_world());
        }
    }
    fn login(&mut self) {
        let login = self.call("ubaa_auth_login", &json!({}));
        assert_ne!(login["readiness"], "none_ready");
        assert!(
            login["routes"]
                .as_array()
                .unwrap()
                .iter()
                .any(|r| r["state"] == "ready")
        );
        assert!(login.get("session_id").is_none());
    }
    fn captcha(&mut self) {
        let reply = self.request(
            "tools/call",
            json!({"name":"ubaa_auth_login","arguments":{"for_operation":"ubaa_finance_incomes"}}),
        );
        let result = &reply["result"];
        assert_eq!(result["isError"], true);
        let error = &result["structuredContent"];
        assert_eq!(error["code"], "auth_required");
        assert!(!error["retryable"].as_bool().unwrap());
        assert!(
            error["message"]
                .as_str()
                .unwrap()
                .contains("ubaa-cli auth login --for-operation finance.incomes")
        );
        assert!(
            result["content"]
                .as_array()
                .unwrap()
                .iter()
                .all(|block| block["type"] == "text")
        );
        for secret in ["synthetic-", "session_id", "image/png", ".png", "answers"] {
            assert!(!reply.to_string().contains(secret));
        }
        assert_eq!(self.call("ubaa_auth_status", &json!({}))["logged_in"], true);
    }
    async fn lifecycle(&mut self) {
        self.list();
        self.error("unknown", &json!({}), "invalid_params");
        self.error(
            "ubaa_bykc_select",
            &json!({"course_id":"invalid"}),
            "invalid_params",
        );
        for name in [
            "ubaa_auth_login",
            "ubaa_auth_interactive_submit",
            "ubaa_auth_reauth_ibuaa",
        ] {
            let error = self.error(
                name,
                &json!({"password":"synthetic-only"}),
                "invalid_params",
            );
            assert!(!error.to_string().contains("synthetic-only"));
        }
        self.login();
        assert_eq!(self.call("ubaa_auth_status", &json!({}))["logged_in"], true);
        let cli = common::Cli::new(common::login::LoginTransport::default()).await;
        let user = cli.run(&["user", "show"], 0).await;
        assert_eq!(self.call("ubaa_user_show", &json!({})), user["data"]);
        let item = self.call(
            "ubaa_agenda_create",
            &json!({"kind":"task","title":"合成待办","due":"2026-12-14T09:00:00+08:00"}),
        );
        assert_eq!(
            self.call("ubaa_agenda_show", &json!({"id":item["id"]})),
            item
        );
        let error = self.error(
            "ubaa_bykc_select",
            &json!({"course_id":42}),
            "outcome_unknown",
        );
        let write = cli.run(&["bykc", "select", "--course-id", "42"], 5).await;
        assert_eq!(error["outcome_unknown"], true);
        assert_eq!(error["retryable"], false);
        assert_eq!(error["exit_code"], 5);
        assert_eq!(error["message"], write["error"]["message"]);
        self.call("ubaa_auth_logout", &json!({}));
        assert_eq!(
            self.call("ubaa_auth_status", &json!({}))["logged_in"],
            false
        );
        self.error("ubaa_user_show", &json!({}), "auth_required");
    }
    fn cancel_queued_write(&mut self) {
        let reading = self.id;
        self.send("tools/call",json!({"name":"ubaa_agenda_create","arguments":{"kind":"task","title":"取消的事项","due":"2026-12-14T09:00:00+08:00"}}));
        for request in [self.id, reading] {
            writeln!(self.input,"{}",json!({"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":request}})).unwrap();
        }
        self.send(
            "tools/call",
            json!({"name":"ubaa_agenda_list","arguments":{"from":"2026-12-14","to":"2026-12-15"}}),
        );
        loop {
            let mut line = String::new();
            assert!(self.output.read_line(&mut line).unwrap() > 0);
            let reply: Value = serde_json::from_str(&line).unwrap();
            if reply["id"] == self.id {
                assert_eq!(
                    reply["result"]["structuredContent"]["data"]["entries"],
                    json!([])
                );
                break;
            }
            assert!(
                reply["error"].is_object()
                    || reply["result"]["structuredContent"]["code"] == "cancelled"
            );
        }
    }
}
fn check(mode: &str) -> String {
    let mut child = Command::new(std::env::current_exe().unwrap())
        .args(["worker", mode])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(if matches!(mode, "disconnect" | "cancel") {
            Stdio::piped()
        } else {
            Stdio::inherit()
        })
        .spawn()
        .unwrap();
    let mut peer = Peer {
        input: child.stdin.take().unwrap(),
        output: BufReader::new(child.stdout.take().unwrap()),
        stateless: mode == "stateless",
        id: 0,
    };

    let instructions = peer.connect();
    match mode {
        "lifecycle" => tokio::runtime::Runtime::new()
            .unwrap()
            .block_on(peer.lifecycle()),
        "captcha" => peer.captcha(),
        "stateless" => {
            peer.list();
            let missing = peer.error("ubaa_auth_login", &json!({}), "auth_required");
            assert!(
                missing["message"]
                    .as_str()
                    .unwrap()
                    .contains("ubaa-cli auth login")
            );
            assert_eq!(
                peer.call("ubaa_auth_status", &json!({}))["logged_in"],
                false
            );
        }
        _ => {
            peer.login();
            peer.send(
                "tools/call",
                json!({"name":"ubaa_user_show","arguments":{}}),
            );
            let mut signal = String::new();
            BufReader::new(child.stderr.take().unwrap())
                .read_line(&mut signal)
                .unwrap();
            assert_eq!(signal.trim(), "已进入模拟查询");
            if mode == "cancel" {
                peer.cancel_queued_write();
            }
        }
    }
    drop(peer.input);
    assert_eq!(child.wait().unwrap().code(), Some(0), "{mode}");
    assert_eq!(peer.output.fill_buf().unwrap().len(), 0);
    eprintln!("MCP {mode} 通过");
    instructions
}
fn main() {
    if std::env::args().nth(1).as_deref() == Some("worker") {
        let rt = tokio::runtime::Runtime::new().unwrap();
        let exit = rt.block_on(async {
            tokio::time::timeout(
                Duration::from_secs(15),
                fixture::run(std::env::args().nth(2).unwrap()),
            )
            .await
            .unwrap()
        });
        rt.shutdown_background();
        std::process::exit(exit);
    }
    let instructions = check("lifecycle");
    assert_eq!(check("stateless"), instructions);
    check("captcha");
    check("cancel");
    check("disconnect");
}
