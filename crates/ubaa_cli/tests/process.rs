use std::io::Write;
use std::process::{Command, Output, Stdio};

fn cli() -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_ubaa-cli"));
    // 即使构建时配置了应用服务，也不允许无状态进程测试读取用户的安装级授权。
    command.env("UBAA_CONFIG_DIR", "invalid-relative-directory");
    command
}

fn json_error(output: &Output, exit: i32, code: &str) -> serde_json::Value {
    assert_eq!(output.status.code(), Some(exit));
    let value: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(value["ok"], false);
    assert_eq!(value["error"]["code"], code);
    assert_eq!(
        value["schemaVersion"],
        ubaa_cli::command::CLI_JSON_SCHEMA_VERSION
    );
    value
}

#[test]
fn 本机导出完整架构只写标准输出() {
    let output = cli().arg("schema").output().unwrap();
    assert_eq!(output.status.code(), Some(0));
    assert_eq!(output.stderr.len(), 0);
    let schema: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
    assert_eq!(schema, ubaa_cli::command::cli_json_schema());
}

#[test]
fn 登录架构按命令名或工具名区分本机输入和对话() {
    let properties = |name: &str| {
        let output = cli().args(["schema", name]).output().unwrap();
        assert!(output.status.success());
        let mut result: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
        result["input_schema"]["properties"].take()
    };
    let command = properties("auth.login");
    assert!(command.get("password").is_some() && command.get("remember_password").is_some());
    for removed in ["window", "auto_login", "captcha_in_chat"] {
        assert!(command.get(removed).is_none());
    }
    let tool = properties("ubaa_auth_login");
    assert_eq!(tool.as_object().unwrap().len(), 1);
    assert!(tool.get("for_operation").is_some());
    assert!(
        properties("ubaa_auth_reauth_ibuaa")
            .get("password")
            .is_none()
    );
    assert!(
        !cli()
            .args(["schema", "ubaa_auth_interactive_submit"])
            .output()
            .unwrap()
            .status
            .success()
    );
}

#[test]
fn 无参数和显式帮助相同且版本只写标准输出() {
    let help = cli().arg("--help").output().unwrap();
    assert!(help.status.success());
    assert!(String::from_utf8_lossy(&help.stdout).contains("ubaa-cli"));
    assert_eq!(help.stderr.len(), 0);
    let empty = cli().output().unwrap();
    assert!(empty.status.success());
    assert_eq!(help.stdout, empty.stdout);
    let version = cli().arg("--version").output().unwrap();
    assert!(version.status.success());
    assert_eq!(
        String::from_utf8(version.stdout).unwrap().trim(),
        concat!("ubaa-cli ", env!("CARGO_PKG_VERSION"))
    );
    assert_eq!(version.stderr.len(), 0);
}

#[test]
fn 无效参数不回显原值() {
    for args in [
        vec!["--json", "--unknown-synthetic"],
        vec![
            "--json",
            "cgyy",
            "reserve",
            "--input-json",
            "unknown-synthetic",
        ],
        vec!["--json", "auth", "login"],
    ] {
        let output = cli().args(args).output().unwrap();
        json_error(&output, 2, "invalid_input");
        assert!(!String::from_utf8_lossy(&output.stdout).contains("unknown-synthetic"));
    }
}

fn wait_with_open_input(mut child: std::process::Child) -> Output {
    let start = std::time::Instant::now();
    while child.try_wait().unwrap().is_none() {
        if start.elapsed() > std::time::Duration::from_secs(5) {
            child.kill().unwrap();
            let _ = child.wait();
            panic!("命令在等待输入管道关闭");
        }
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
    child.wait_with_output().unwrap()
}

#[test]
fn 登录输入两行后无需等待管道关闭() {
    let mut child = cli()
        .args([
            "--json",
            "auth",
            "login",
            "--username-stdin",
            "--password-stdin",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child
        .stdin
        .as_mut()
        .unwrap()
        .write_all(b"fixture-a\n\n")
        .unwrap();
    let output = wait_with_open_input(child);
    json_error(&output, 2, "invalid_input");
    assert_eq!(output.stderr.len(), 0);
    assert!(!String::from_utf8_lossy(&output.stdout).contains("fixture-a"));
}

#[test]
fn 按操作标识和工具名查询同一架构() {
    let mut entries = vec![];
    for id in ["libbook.reserve", "ubaa_libbook_reserve"] {
        let output = cli().args(["schema", id]).output().unwrap();
        assert!(output.status.success());
        let entry: serde_json::Value = serde_json::from_slice(&output.stdout).unwrap();
        assert_eq!(entry["id"], "libbook.reserve");
        assert_eq!(entry["kind"], "school_write");
        entries.push(entry);
    }
    assert_eq!(entries[0], entries[1]);
}
#[test]
fn 别名定位同一命令并拒绝过期入口() {
    for (alias, canonical) in [
        (["dorm", "elec"], ["dormitory", "electricity"]),
        (["schedule", "current"], ["schedule", "week"]),
        (["finance", "reimburse"], ["finance", "reimbursements"]),
    ] {
        let help = |args| {
            let out = cli().args(args).arg("--help").output().unwrap();
            assert!(out.status.success());
            out.stdout
        };
        assert_eq!(help(alias), help(canonical));
    }
    for args in [
        vec!["mcp", "grant"],
        vec!["mcp", "revoke"],
        vec!["mcp", "status"],
        vec!["agenda", "clear", "--confirm-local-write"],
        vec!["bykc", "select", "--confirm-write"],
        vec!["schema", "unknown"],
    ] {
        json_error(
            &cli().arg("--json").args(args).output().unwrap(),
            2,
            "invalid_input",
        );
    }
}
#[test]
fn 标准流服务在打开账号前支持握手和列举() {
    let mut child = cli()
        .args(["mcp", "serve"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let mut input = child.stdin.take().unwrap();
    let mut output = std::io::BufReader::new(child.stdout.take().unwrap());
    let mut receive = || {
        use std::io::BufRead;
        let mut line = String::new();
        output.read_line(&mut line).unwrap();
        serde_json::from_str::<serde_json::Value>(&line).unwrap()
    };
    writeln!(
        input,
        "{}",
        serde_json::json!({
            "jsonrpc": "2.0",
            "id": 1,
            "method": "initialize",
            "params": {
                "protocolVersion": "2025-11-25",
                "capabilities": {},
                "clientInfo": {"name": "fixture", "version": "1"}
            }
        })
    )
    .unwrap();
    assert!(receive()["result"]["capabilities"]["tools"].is_object());
    writeln!(
        input,
        "{}",
        serde_json::json!({"jsonrpc":"2.0","method":"notifications/initialized"})
    )
    .unwrap();
    writeln!(
        input,
        "{}",
        serde_json::json!({"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}})
    )
    .unwrap();
    assert_eq!(
        receive()["result"]["tools"].as_array().unwrap().len(),
        ubaa_cli::ops::mcp_catalog().len()
    );
    drop(input);
    assert!(child.wait().unwrap().success());
}
