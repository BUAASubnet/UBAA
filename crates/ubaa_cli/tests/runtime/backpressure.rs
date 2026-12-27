use super::{
    Capture, CommandControl, Duration, Instant, Streams, Write, argv, failure, io, run_with,
};
use std::sync::mpsc;
use tokio::sync::oneshot;
use ubaa_core::facade::{BhpanTransferPhase, bhpan::BhpanTransfer};

struct Blocked {
    entered: Option<oneshot::Sender<()>>,
    resume: mpsc::Receiver<()>,
    bytes: Capture,
    wait_for_json: bool,
}
impl Write for Blocked {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        self.bytes.0.lock().unwrap().extend_from_slice(data);
        if self.wait_for_json && !data.ends_with(b"\n") {
            return Ok(data.len());
        }
        if let Some(entered) = self.entered.take() {
            entered.send(()).unwrap();
            self.resume.recv().map_err(|_| io::ErrorKind::BrokenPipe)?;
        }
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
fn blocked(
    bytes: Capture,
    wait_for_json: bool,
) -> (Blocked, oneshot::Receiver<()>, mpsc::Sender<()>) {
    let (entered, wait) = oneshot::channel();
    let (release, resume) = mpsc::channel();
    (
        Blocked {
            entered: Some(entered),
            resume,
            bytes,
            wait_for_json,
        },
        wait,
        release,
    )
}

#[tokio::test]
async fn 标准输出阻塞期间取消或到期只交付一次() {
    for (cancel, exit) in [(true, 7), (false, 5)] {
        let out = Capture::default();
        let (writer, entered, release) = blocked(out.clone(), true);
        let streams = Streams::new(io::empty(), writer, io::sink());
        let control = CommandControl::new(Instant::now(), Duration::from_secs(1));
        let task = tokio::spawn(run_with(
            argv(&["--json", "user", "show"]),
            control.clone(),
            streams,
            |_| async { failure() },
        ));
        tokio::time::timeout(Duration::from_secs(5), entered)
            .await
            .unwrap()
            .unwrap();
        assert!(control.check().is_ok());
        if cancel {
            control.cancel();
        } else {
            let _ = control.run(std::future::pending::<()>()).await;
        }
        release.send(()).unwrap();
        assert_eq!(task.await.unwrap(), exit);
        let result: serde_json::Value = serde_json::from_str(&out.text()).unwrap();
        assert_eq!(result["error"]["code"], "authentication_required");
    }
}

#[tokio::test]
async fn 进度写入阻塞到期时不等待消费者且取消原传输() {
    let out = Capture::default();
    let err = Capture::default();
    let (writer, entered, release) = blocked(err.clone(), false);
    let streams = Streams::new(io::empty(), out.clone(), writer);
    let args = argv(&[
        "--json",
        "bhpan",
        "download",
        "/notes.txt",
        "--output",
        "fixture.txt",
    ]);
    let transfer = BhpanTransfer::new();
    let active = transfer.clone();
    let control = CommandControl::new(Instant::now(), Duration::from_millis(1500));
    let (complete, late) = oneshot::channel();
    let task = tokio::spawn(run_with(args, control.clone(), streams, |req| async move {
        *req.transfer.lock().unwrap() = Some(active);
        late.await.unwrap()
    }));
    tokio::time::timeout(Duration::from_secs(5), entered)
        .await
        .unwrap()
        .unwrap();
    assert!(control.check().is_ok());
    let result = tokio::time::timeout(Duration::from_secs(6), task).await;
    release.send(()).unwrap();
    assert_eq!(result.unwrap().unwrap(), 5);
    assert_eq!(transfer.progress().phase, BhpanTransferPhase::Cancelled);
    assert!(err.text().contains("排队"));
    assert!(complete.send(failure()).is_err());
    assert!(!out.text().contains("authentication_required"));
}

struct FullPipe(io::PipeWriter, Option<tokio::sync::oneshot::Sender<()>>);
impl Write for FullPipe {
    fn write(&mut self, _: &[u8]) -> io::Result<usize> {
        self.1.take().unwrap().send(()).unwrap();
        // 读端保持打开但不消费，写满系统管道后只能由测试释放。
        loop {
            self.0.write_all(&[0; 8192])?;
        }
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

#[tokio::test]
async fn 本机日程输出堵塞超过进程收尾上限仍退出七() {
    let (reader, writer) = io::pipe().unwrap();
    let (tx, rx) = tokio::sync::oneshot::channel();
    let streams = Streams::new(
        io::Cursor::new(b"{"),
        FullPipe(writer, Some(tx)),
        io::sink(),
    );
    let argv = [
        "ubaa-cli",
        "--json",
        "agenda",
        "create",
        "--input",
        "-",
        "--confirm-local-write",
    ]
    .map(Into::into)
    .to_vec();
    let control = CommandControl::new(std::time::Instant::now(), Duration::from_millis(500));
    let task = tokio::spawn(ubaa_cli::run_desktop(argv, control, streams));
    tokio::time::timeout(Duration::from_secs(5), rx)
        .await
        .unwrap()
        .unwrap();
    let code = tokio::time::timeout(Duration::from_secs(6), task).await;
    drop(reader);
    assert_eq!(code.unwrap().unwrap(), 7);
}
