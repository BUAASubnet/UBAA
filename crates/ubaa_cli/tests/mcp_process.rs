use std::io::Write;
use std::process::{Command, Stdio};

fn cli() -> Command {
    let mut command = Command::new(env!("CARGO_BIN_EXE_ubaa-cli"));
    command.env("UBAA_CONFIG_DIR", "invalid-relative-directory");
    command
}

#[test]
fn 帮助可发现独立授权和标准流服务() {
    for args in [vec!["--help"], vec!["mcp", "--help"]] {
        let out = cli().args(&args).output().unwrap();
        assert!(out.status.success());
        assert!(String::from_utf8_lossy(&out.stdout).contains("mcp serve"));
        if args[0] == "mcp" {
            assert!(String::from_utf8_lossy(&out.stdout).contains("--all-readonly"));
        }
    }
}

#[test]
fn 配置目录可放在服务命令前后且拒绝重复或相对路径() {
    let root = ubaa_test_support::test_temp_dir("cli_mcp_config").unwrap();
    let path = root.to_str().unwrap();
    for args in [
        vec!["--config-dir", path, "mcp", "--help"],
        vec!["mcp", "--help", "--config-dir", path],
    ] {
        assert!(cli().args(args).output().unwrap().status.success());
    }
    for args in [
        vec!["mcp", "--help", "--config-dir", "relative"],
        vec!["--config-dir", path, "mcp", "--config-dir", path, "--help"],
    ] {
        assert_eq!(cli().args(args).output().unwrap().status.code(), Some(2));
    }
}

#[test]
fn 管道批准不打开材料() {
    let mut child = cli()
        .args([
            "mcp",
            "grant",
            "--all-readonly",
            "--campus",
            "沙河",
            "--agenda-write",
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let _ = writeln!(child.stdin.as_mut().unwrap(), "确认授权");
    let output = child.wait_with_output().unwrap();
    assert_eq!(output.status.code(), Some(2));
    assert_eq!(output.stdout.len(), 0);
    assert!(String::from_utf8_lossy(&output.stderr).contains("终端"));
}
