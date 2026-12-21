use std::ffi::OsString;
use std::io::{self, Cursor, Write};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use ubaa_cli::command::{CommandClass, CommandControl};
use ubaa_cli::{Delivery, Outcome, Request, Streams, run_with};
use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaError};

#[derive(Default, Clone)]
struct Capture(Arc<Mutex<Vec<u8>>>);
impl Capture {
    fn text(&self) -> String {
        String::from_utf8(self.0.lock().unwrap().clone()).unwrap()
    }
}
impl Write for Capture {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        let n = data.len().min(3);
        self.0.lock().unwrap().extend_from_slice(&data[..n]);
        Ok(n)
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
fn argv(args: &[&str]) -> Vec<OsString> {
    std::iter::once("ubaa-cli")
        .chain(args.iter().copied())
        .map(OsString::from)
        .collect()
}
async fn unexpected(_: Request) -> Delivery {
    panic!("不应打开账号服务")
}
fn failure() -> Delivery {
    Delivery::new(Outcome::Error(UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "合成认证失败",
    )))
}

#[tokio::test]
async fn 导出架构不进入账号层() {
    let stdout = Capture::default();
    let stderr = Capture::default();
    let streams = Streams::new(Cursor::new([]), stdout.clone(), stderr.clone());
    assert_eq!(
        run_with(
            argv(&["schema"]),
            CommandControl::default(),
            streams,
            unexpected
        )
        .await,
        0
    );
    assert_eq!(stderr.text(), "");
    let schema: serde_json::Value = serde_json::from_str(&stdout.text()).unwrap();
    assert_eq!(
        schema["$schema"],
        "https://json-schema.org/draft/2020-12/schema"
    );
}

#[tokio::test]
async fn 帮助和无效输入不进入账号层且短写不丢字节() {
    for (args, code) in [
        (vec!["--help"], 0),
        (
            vec![
                "--json",
                "auth",
                "login",
                "--password-stdin",
                "--username-stdin",
            ],
            2,
        ),
        (
            vec![
                "--json",
                "cgyy",
                "submit",
                "--confirm-write",
                "--request-stdin",
            ],
            2,
        ),
        (
            vec![
                "--json",
                "agenda",
                "create",
                "--input",
                "-",
                "--confirm-local-write",
            ],
            2,
        ),
    ] {
        let out = Capture::default();
        let io = Streams::new(Cursor::new(b" \n"), out.clone(), io::sink());
        assert_eq!(
            run_with(argv(&args), CommandControl::default(), io, unexpected).await,
            code
        );
        if code == 0 {
            assert!(out.text().contains("北航统一认证命令行客户端"));
        } else {
            let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
            assert_eq!(value["error"]["code"], "invalid_input");
        }
    }
}

#[tokio::test]
async fn 完成输入后只将准备好的命令交给一次回调() {
    let out = Capture::default();
    let err = Capture::default();
    let streams = Streams::new(
        Cursor::new(b"fixture-a\r\nsynthetic-only\n"),
        out.clone(),
        err.clone(),
    );
    let code = run_with(
        argv(&[
            "--json",
            "--config-dir",
            ".",
            "auth",
            "login",
            "--username-stdin",
            "--password-stdin",
        ]),
        CommandControl::default(),
        streams,
        |req| async move {
            assert_eq!(req.plan.requirements().class, CommandClass::ExplicitAuth);
            assert_eq!(
                req.plan.requirements().config_dir.unwrap(),
                std::path::Path::new(".")
            );
            failure()
        },
    )
    .await;
    assert_eq!(code, 3);
    assert!(!out.text().contains("synthetic-only"));
    assert_eq!(err.text(), "");
    let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
    assert_eq!(value["error"]["code"], "authentication_required");
}

#[tokio::test]
async fn 命令期限覆盖等待且区分日程和在线退出码() {
    for (args, code, error) in [
        (vec!["--json", "agenda", "unsynced"], 7, "storage"),
        (vec!["--json", "user", "show"], 5, "timeout"),
    ] {
        let out = Capture::default();
        let err = Capture::default();
        let control = CommandControl::new(Instant::now(), Duration::from_millis(45));
        let streams = Streams::new(io::empty(), out.clone(), err.clone());
        let exit = run_with(argv(&args), control, streams, |_| std::future::pending()).await;
        assert_eq!(exit, code);
        assert!(err.text().contains("期限"));
        let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
        assert_eq!(value["error"]["code"], error);
    }
}

#[tokio::test]
async fn 写入在途取消只交付一次停止诊断并撤销传输() {
    let out = Capture::default();
    let streams = Streams::new(io::empty(), out.clone(), io::sink());
    let transfer = ubaa_core::facade::bhpan::BhpanTransfer::new();
    let observed = transfer.clone();
    let code = run_with(
        argv(&[
            "--json",
            "bykc",
            "select",
            "--course-id",
            "42",
            "--confirm-write",
        ]),
        CommandControl::default(),
        streams,
        |req| async move {
            *req.transfer.lock().unwrap() = Some(transfer);
            req.control.cancel();
            failure()
        },
    )
    .await;
    assert_eq!(code, 7);
    let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
    assert!(
        value["error"]["message"]
            .as_str()
            .unwrap()
            .contains("禁止自动重试")
    );
    assert_eq!(
        observed.progress().phase,
        ubaa_core::facade::BhpanTransferPhase::Cancelled
    );
}

struct Broken(bool);
impl Write for Broken {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        if self.0 {
            Ok(data.len())
        } else {
            Err(io::ErrorKind::BrokenPipe.into())
        }
    }
    fn flush(&mut self) -> io::Result<()> {
        Err(io::ErrorKind::BrokenPipe.into())
    }
}
#[tokio::test]
async fn 断管以及任一流刷新失败均不能报告成功() {
    for streams in [
        Streams::new(io::empty(), Broken(false), io::sink()),
        Streams::new(io::empty(), Broken(true), io::sink()),
        Streams::new(io::empty(), io::sink(), Broken(true)),
    ] {
        assert_eq!(
            run_with(
                argv(&["--version"]),
                CommandControl::default(),
                streams,
                unexpected
            )
            .await,
            7
        );
    }
}

struct WaitForRelease(std::sync::mpsc::Receiver<()>);
impl io::Read for WaitForRelease {
    fn read(&mut self, _: &mut [u8]) -> io::Result<usize> {
        let _ = self.0.recv_timeout(Duration::from_secs(5));
        Ok(0)
    }
}
#[tokio::test]
async fn 管道未关闭时总期限仍可结束输入() {
    let (release, wait) = std::sync::mpsc::channel();
    let out = Capture::default();
    let streams = Streams::new(
        io::BufReader::new(WaitForRelease(wait)),
        out.clone(),
        io::sink(),
    );
    let control = CommandControl::new(Instant::now(), Duration::from_millis(80));
    let work = run_with(
        argv(&[
            "--json",
            "auth",
            "login",
            "--username",
            "fixture-a",
            "--password-stdin",
        ]),
        control,
        streams,
        unexpected,
    );
    let result = tokio::time::timeout(Duration::from_secs(2), work).await;
    drop(release);
    assert_eq!(result.unwrap(), 5);
    let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
    assert_eq!(value["error"]["code"], "timeout");
}

#[tokio::test]
async fn 云盘进度只向标准错误写一次相同阶段() {
    let out = Capture::default();
    let err = Capture::default();
    let streams = Streams::new(io::empty(), out.clone(), err.clone());
    let args = argv(&[
        "--json",
        "bhpan",
        "download",
        "/notes.txt",
        "--output",
        "fixture.txt",
    ]);
    let code = run_with(args, CommandControl::default(), streams, |req| async move {
        *req.transfer.lock().unwrap() = Some(ubaa_core::facade::bhpan::BhpanTransfer::new());
        tokio::time::sleep(Duration::from_millis(1100)).await;
        failure()
    })
    .await;
    assert_eq!(code, 3);
    assert_eq!(err.text().lines().count(), 1);
    assert!(err.text().contains("排队"));
    let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
    assert_eq!(value["error"]["code"], "authentication_required");
}

#[tokio::test]
async fn 进度输出断管撤销同一命令与传输() {
    let streams = Streams::new(io::empty(), io::sink(), Broken(false));
    let args = argv(&[
        "--json",
        "bhpan",
        "download",
        "/notes.txt",
        "--output",
        "fixture.txt",
    ]);
    let control = CommandControl::default();
    let transfer = ubaa_core::facade::bhpan::BhpanTransfer::new();
    let active = transfer.clone();
    let work = run_with(args, control.clone(), streams, |request| async move {
        *request.transfer.lock().unwrap() = Some(active);
        std::future::pending().await
    });
    assert_eq!(
        tokio::time::timeout(Duration::from_secs(5), work)
            .await
            .unwrap(),
        7
    );
    assert_eq!(
        control.check(),
        Err(ubaa_cli::command::StopReason::Cancelled)
    );
    assert_eq!(
        transfer.progress().phase,
        ubaa_core::facade::BhpanTransferPhase::Cancelled
    );
}

#[tokio::test]
async fn 输入超过上限不打开账号也不回显正文() {
    let out = Capture::default();
    let streams = Streams::new(Cursor::new(vec![b'x'; 1_048_577]), out.clone(), io::sink());
    let args = argv(&[
        "--json",
        "cgyy",
        "submit",
        "--request-stdin",
        "--confirm-write",
    ]);
    let code = run_with(args, CommandControl::default(), streams, unexpected).await;
    assert_eq!(code, 2);
    assert!(!out.text().contains("xxxx"));
}

struct CancelOnFlush(CommandControl);
impl Write for CancelOnFlush {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        Ok(bytes.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        self.0.cancel();
        Ok(())
    }
}

#[tokio::test]
async fn 空标准错误流最终刷新时取消也不返回成功() {
    let control = CommandControl::default();
    let streams = Streams::new(io::empty(), io::sink(), CancelOnFlush(control.clone()));
    let code = run_with(argv(&["--version"]), control, streams, unexpected).await;
    assert_eq!(code, 7);
}
#[tokio::test]
async fn 空密码在打开账号材料前失败() {
    let input = Streams::new(Cursor::new(b"fixture-a\n\n"), io::sink(), io::sink());
    assert_eq!(
        run_with(
            argv(&[
                "--json",
                "auth",
                "login",
                "--username-stdin",
                "--password-stdin"
            ]),
            CommandControl::default(),
            input,
            unexpected
        )
        .await,
        2
    );
}

struct RevokeOnFlush(std::path::PathBuf);
impl Write for RevokeOnFlush {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        Ok(bytes.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        std::fs::write(&self.0, "UBAA1:2")
    }
}
#[tokio::test]
async fn 空流最终刷新时账号被撤销不能交付原退出码() {
    let root = ubaa_test_support::test_temp_dir("cli_delivery").unwrap();
    std::fs::File::create(root.join("materials.lock")).unwrap();
    std::fs::write(root.join("transaction.v1"), "UBAA1:C").unwrap();
    std::fs::write(root.join("account-generation.v1"), "UBAA1:1").unwrap();
    let guard = ubaa_core::facade::SharedAccountGuard::new(root.path(), 1).unwrap();
    let streams = Streams::new(
        Cursor::new(b""),
        io::sink(),
        RevokeOnFlush(root.join("account-generation.v1")),
    );
    let code = run_with(
        argv(&["--json", "user", "show"]),
        CommandControl::default(),
        streams,
        |_| async move {
            Delivery {
                scope: Some(guard),
                ..failure()
            }
        },
    )
    .await;
    assert_eq!(code, 7);
}

#[tokio::test]
async fn 阳光长跑无效时间或缺照片时不读取账号材料() {
    let root = ubaa_test_support::test_temp_dir("cli_missing_photo").unwrap();
    let missing = root.join("missing_photo.jpg");
    for (start, end) in [
        ("bad-time", "bad-time"),
        ("2026-11-05 08:00", "2026-11-05 09:00"),
    ] {
        let args = argv(&[
            "--json",
            "ygdk",
            "submit",
            "--classify-id",
            "1",
            "--item-id",
            "1",
            "--start-time",
            start,
            "--end-time",
            end,
            "--photo",
            missing.to_str().unwrap(),
            "--confirm-write",
        ]);
        let out = Capture::default();
        let io = Streams::new(Cursor::new(b""), out.clone(), io::sink());
        assert_eq!(
            run_with(args, CommandControl::default(), io, unexpected).await,
            2
        );
        let result: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
        assert_eq!(result["error"]["code"], "invalid_input");
    }
}

#[tokio::test]
async fn 配置路径为文件时在提示密码前拒绝() {
    let root = ubaa_test_support::test_temp_dir("cli_bad_config").unwrap();
    let file = root.join("file");
    std::fs::write(&file, b"").unwrap();
    let err = Capture::default();
    let streams = Streams::new(Cursor::new(b""), io::sink(), err.clone());
    let args = argv(&[
        "--config-dir",
        file.to_str().unwrap(),
        "auth",
        "login",
        "--username",
        "synthetic",
    ]);
    assert_eq!(
        run_with(args, CommandControl::default(), streams, unexpected).await,
        7
    );
    assert!(!err.text().contains("密码："));
}

#[tokio::test]
async fn 日程范围时间与正文错误不打开账号材料() {
    for args in [
        vec![
            "delete",
            "--id",
            "11111111-1111-4111-8111-111111111111",
            "--scope",
            "this",
            "--confirm-local-write",
        ],
        vec![
            "complete",
            "--id",
            "11111111-1111-4111-8111-111111111111",
            "--at",
            "not-time",
            "--confirm-local-write",
        ],
        vec!["list", "--from", "2026-12-02", "--to", "2026-12-01"],
        vec!["create", "--input", "-", "--confirm-local-write"],
    ] {
        let streams = Streams::new(Cursor::new(b"{invalid"), io::sink(), io::sink());
        let args = argv(&[vec!["--json", "agenda"], args].concat());
        assert_eq!(
            run_with(args, CommandControl::default(), streams, unexpected).await,
            2
        );
    }
}

#[path = "runtime/backpressure.rs"]
mod backpressure;
