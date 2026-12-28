use std::ffi::OsString;
use std::io::{self, Cursor, Write};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use ubaa_cli::{Streams, command::CommandControl, ops::OperationContext, run_with, session::Error};
use ubaa_core::facade::UbaaError;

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
async fn unexpected(_: Option<std::path::PathBuf>) -> Result<OperationContext, Error> {
    panic!("不应打开账号服务")
}
fn failure() -> Result<OperationContext, Error> {
    Err(UbaaError::authentication_required("合成认证失败").into())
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
        (vec!["--json", "cgyy", "reserve", "--input", "-"], 2),
        (vec!["--json", "agenda", "create", "--input", "-"], 2),
    ] {
        let out = Capture::default();
        let io = Streams::new(Cursor::new(b" \n"), out.clone(), io::sink());
        assert_eq!(
            run_with(argv(&args), CommandControl::default(), io, unexpected).await,
            code
        );
        if code == 0 {
            assert!(out.text().contains("UBAA 校园服务命令行"));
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
            "auth",
            "login",
            "--username-stdin",
            "--password-stdin",
        ]),
        CommandControl::default(),
        streams,
        |req| async move {
            assert!(req.is_none());
            failure()
        },
    )
    .await;
    assert_eq!(code, 3);
    assert!(!out.text().contains("synthetic-only"));
    assert_eq!(err.text(), "");
    let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
    assert_eq!(value["error"]["code"], "auth_required");
}

#[tokio::test]
async fn 命令期限覆盖本地和在线操作的账号等待() {
    for (args, code, error) in [
        (vec!["--json", "agenda", "unsynced"], 5, "timeout"),
        (vec!["--json", "user", "show"], 5, "timeout"),
    ] {
        let out = Capture::default();
        let err = Capture::default();
        let control = CommandControl::new(Instant::now(), Duration::from_millis(45));
        let streams = Streams::new(io::empty(), out.clone(), err.clone());
        let exit = run_with(argv(&args), control, streams, |_| std::future::pending()).await;
        assert_eq!(exit, code);
        assert_eq!(err.text(), "");
        let value: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
        assert_eq!(value["error"]["code"], error);
    }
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
async fn 输入超过上限不打开账号也不回显正文() {
    let out = Capture::default();
    let streams = Streams::new(Cursor::new(vec![b'x'; 1_048_577]), out.clone(), io::sink());
    let args = argv(&["--json", "cgyy", "reserve", "--input", "-"]);
    let code = run_with(args, CommandControl::default(), streams, unexpected).await;
    assert_eq!(code, 2);
    assert!(!out.text().contains("xxxx"));
}

struct CancelOnFlush(CommandControl, usize);
impl Write for CancelOnFlush {
    fn write(&mut self, bytes: &[u8]) -> io::Result<usize> {
        Ok(bytes.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        self.1 -= 1;
        if self.1 == 0 {
            self.0.cancel();
        }
        Ok(())
    }
}

#[tokio::test]
async fn 标准输出数据刷新尚未确认时取消不能返回成功() {
    let control = CommandControl::default();
    let streams = Streams::new(io::empty(), CancelOnFlush(control.clone(), 1), io::sink());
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

#[path = "runtime/backpressure.rs"]
mod backpressure;

#[tokio::test]
async fn 最后空刷新时取消返回七() {
    let control = CommandControl::default();
    let streams = Streams::new(io::empty(), CancelOnFlush(control.clone(), 2), io::sink());
    let code = run_with(argv(&["--version"]), control, streams, unexpected).await;
    assert_eq!(code, 7);
}
