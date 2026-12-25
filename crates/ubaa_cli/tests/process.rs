#[cfg(unix)]
use std::io::Read;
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
fn 参数和写入确认错误不读取输入且不回显参数() {
    for args in [
        vec!["--json", "--unknown-synthetic"],
        vec!["--json", "cgyy", "submit", "--request-stdin"],
        vec!["--json", "auth", "login"],
    ] {
        let output = cli().args(args).output().unwrap();
        json_error(&output, 2, "invalid_input");
        assert!(!String::from_utf8_lossy(&output.stdout).contains("unknown-synthetic"));
    }
}

#[test]
fn 用户名无效时在密码提示前拒绝() {
    let mut child = cli()
        .args(["auth", "login"])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    child.stdin.as_mut().unwrap().write_all(b"  \n").unwrap();
    let result = child.wait_with_output().unwrap();
    assert_eq!(result.status.code(), Some(2));
    let err = String::from_utf8(result.stderr).unwrap();
    assert!(err.contains("用户名："));
    assert!(!err.contains("密码："));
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

#[cfg(unix)]
#[test]
fn 终止信号能中断等待密码的进程() {
    for signal in ["-INT", "-TERM"] {
        let mut child = cli()
            .args(["auth", "login", "--username", "fixture-a"])
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .unwrap();
        let mut prompt = [0; "密码：".len()];
        child
            .stderr
            .as_mut()
            .unwrap()
            .read_exact(&mut prompt)
            .unwrap();
        assert_eq!(prompt, "密码：".as_bytes());
        assert!(
            Command::new("kill")
                .arg(signal)
                .arg(child.id().to_string())
                .status()
                .unwrap()
                .success()
        );
        let result = wait_with_open_input(child);
        assert_eq!(result.status.code(), Some(7));
        assert!(String::from_utf8_lossy(&result.stderr).contains("取消"));
    }
}
