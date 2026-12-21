//! 真 FFI 跨进程测试子进程，只接收宿主指定的合成材料和回环目录。
use std::{
    ffi::OsString,
    path::{Path, PathBuf},
    process::ExitCode,
};
use ubaa_cli::command::CommandControl;
use ubaa_cli::{Streams, run_with_session};
use ubaa_runtime::Session;
use ubaa_runtime::vault::Vault;

// Core 的 ux-sim 在未配置时可打开普通传输。这里只接受 SimCampusServer 的固定回环格式。
fn validate_fixture(root: &Path) -> bool {
    let Ok(raw) = std::fs::read_to_string(root.join(".ubaa_ux_sim_url")) else {
        return false;
    };
    raw.trim()
        .strip_prefix("http://127.0.0.1:")
        .is_some_and(|port| {
            // URL 解析会省略 HTTP 的默认端口，Core 将不再识别该回环配置。
            port.bytes().all(|b| b.is_ascii_digit())
                && port.parse::<u16>().is_ok_and(|n| n != 0 && n != 80)
        })
}

async fn run(root: PathBuf, args: impl Iterator<Item = OsString>, streams: Streams) -> i32 {
    if !root.is_absolute() || !validate_fixture(&root) {
        return 7;
    }
    let Ok(vault) = Vault::synthetic(&root, &root) else {
        return 7;
    };
    let mut args = args.peekable();
    if args.peek().is_some_and(|value| value == "fixture-mcp") {
        let Ok(session) = Session::open(root, vault.into(), || true).await else {
            return 7;
        };
        return match args.nth(1).as_deref().and_then(std::ffi::OsStr::to_str) {
            Some("serve") => {
                ubaa_cli::mcp::serve(session, |_| Err(ubaa_runtime::Error::Material)).await
            }
            Some("grant") => {
                if session
                    .grant_mcp(ubaa_runtime::McpScope {
                        agenda_read: true,
                        ..Default::default()
                    })
                    .await
                    .is_ok()
                {
                    0
                } else {
                    7
                }
            }
            Some("revoke") if session.revoke_mcp().await.is_ok() => 0,
            _ => 7,
        };
    }
    let arguments = [
        OsString::from("ubaa-cli"),
        OsString::from("--json"),
        OsString::from("--config-dir"),
        root.clone().into_os_string(),
    ]
    .into_iter()
    .chain(args)
    .collect();
    run_with_session(
        arguments,
        CommandControl::default(),
        streams,
        move |_, control| Session::open(root, vault.into(), move || control.check().is_ok()),
    )
    .await
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    let mut args = std::env::args_os().skip(1);
    let Some(root) = args.next() else {
        return ExitCode::from(7);
    };
    let code = run(PathBuf::from(root), args, Streams::stdio()).await;
    ExitCode::from(u8::try_from(code).unwrap_or(7))
}

#[cfg(test)]
mod tests {
    use super::validate_fixture;
    use ubaa_test_support::test_temp_dir;

    #[test]
    fn 缺少回环地址或指向外部时绝不回落生产传输() {
        let root = test_temp_dir("cli_loopback").unwrap();
        assert!(!validate_fixture(&root));
        for (value, valid) in [
            ("http://example.org:8080", false),
            ("http://127.0.0.1:0", false),
            ("http://127.0.0.1:80", false),
            ("http://127.0.0.1:1234", true),
        ] {
            std::fs::write(root.join(".ubaa_ux_sim_url"), value).unwrap();
            assert_eq!(validate_fixture(&root), valid);
        }
    }
    #[tokio::test]
    async fn 合成文件跨句柄读写并拒绝已撤销日程() {
        use super::{Streams, Vault, run};
        use std::io::{self, Cursor};
        let root = test_temp_dir("cli_shared_materials").unwrap();
        std::fs::write(root.join(".ubaa_ux_sim_url"), "http://127.0.0.1:1").unwrap();
        let host = Vault::synthetic(root.path(), root.path()).unwrap();
        let publish = |generation: u64, active: bool| {
            host.coordinate(|tx| {
                let alias = "0123456789abcdef0123456789abcdef";
                let index = serde_json::json!({
                    "revision":generation,"pending":null,"canRestore":active,
                    "owner":{"dataId":alias,"username":"synthetic"}
                });
                tx.write("account-state.v1", &index.to_string())?;
                tx.publish_account_generation(generation)
            })
        };
        for (generation, active, exit) in [(1, true, 0), (2, false, 3)] {
            publish(generation, active).unwrap();
            let streams = Streams::new(Cursor::new(b""), io::sink(), io::sink());
            let args = ["agenda", "unsynced"].into_iter().map(Into::into);
            assert_eq!(run(root.path().into(), args, streams).await, exit);
        }
    }
}
