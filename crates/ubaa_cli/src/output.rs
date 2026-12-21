use crate::command::{
    Command, CommandControl, CommandPlan, StopReason,
    agenda::{LocalError, render_agenda_error, sync::AgendaSyncCommandResult},
    runtime::{OutputReader, OutputWriter, bounded_output},
};
use crate::{Delivery, Outcome};
use std::{
    io::{self, Write},
    sync::{Arc, Mutex},
    time::Duration,
};
use ubaa_core::facade::{AgendaSyncError, ErrorCode, SharedAccountGuard, bhpan::BhpanTransfer};

#[derive(Clone)]
pub(super) struct Destination(Arc<Mutex<Box<dyn Write + Send>>>);
impl Destination {
    pub fn new(stream: impl Write + Send + 'static) -> Self {
        Self(Arc::new(Mutex::new(Box::new(stream))))
    }
    fn write(&self, bytes: &[u8]) -> io::Result<()> {
        let mut stream = self.0.lock().map_err(|_| io::Error::other("输出已停止"))?;
        stream.write_all(bytes)?;
        stream.flush()
    }
    pub async fn message(&self, message: String) -> Result<(), ()> {
        let dest = self.clone();
        tokio::task::spawn_blocking(move || dest.write(message.as_bytes()))
            .await
            .map_err(|_| ())?
            .map_err(|_| ())
    }
    fn drain(self, mut reader: OutputReader) -> io::Result<()> {
        while let Some(chunk) = reader.read()? {
            if let Err(error) = self.write(&chunk.bytes) {
                reader.fail();
                return Err(error);
            }
            reader.acknowledge();
        }
        self.write(&[])
    }
}

pub(super) async fn with_progress(
    work: impl Future<Output = Delivery>,
    transfer: &Mutex<Option<BhpanTransfer>>,
    stderr: &Destination,
) -> Result<Delivery, ()> {
    let mut previous = None;
    tokio::pin!(work);
    loop {
        tokio::select! {
            biased;
            result = &mut work => return Ok(result),
            () = tokio::time::sleep(Duration::from_millis(500)) => {}
        }
        let line = transfer
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .map(|t| crate::command::bhpan::progress_line(&t.progress()));
        if let Some(line) = line
            && previous.as_ref() != Some(&line)
        {
            let report = stderr.message(line.clone());
            tokio::pin!(report);
            tokio::select! {
                result = &mut work => {
                    report.await?;
                    return Ok(result);
                }
                written = &mut report => written?,
            }
            previous = Some(line);
        }
    }
}

pub(super) fn render(
    outcome: Outcome,
    plan: &CommandPlan,
    control: &CommandControl,
    out: &mut OutputWriter,
    err: &mut OutputWriter,
) -> i32 {
    let cli = plan.cli();
    let json = cli.json;
    if !matches!(outcome, Outcome::Command(_))
        && let Err(reason) = control.check()
        && (out.allow_cleanup().is_err()
            || err.allow_cleanup().is_err()
            || writeln!(err, "{}", reason.message()).is_err())
    {
        return 7;
    }
    match outcome {
        Outcome::Agenda(result) => result.render(json, control, out, err),
        Outcome::AgendaSync(result) => result.render(json, control, out, err),
        Outcome::Command(handle) => handle.render_bounded(control, out, err),
        Outcome::LocalError(error) => {
            let Command::Agenda(args) = &cli.command else {
                return 7;
            };
            render_agenda_error(json, args.command.operation(), error, out, err)
        }
        Outcome::Error(error) => {
            let Command::Agenda(args) = &cli.command else {
                return crate::command::render_startup_error(json, cli.feature(), error, out, err);
            };
            if matches!(args.command, crate::command::AgendaCommand::Sync { .. }) {
                return AgendaSyncCommandResult(Err(AgendaSyncError::Remote(error)))
                    .render(json, control, out, err);
            }
            let local = if error.code == ErrorCode::InvalidInput {
                LocalError::InvalidInput
            } else {
                LocalError::Storage
            };
            render_agenda_error(json, args.command.operation(), local, out, err)
        }
    }
}

/// 两条流分别消费，只有实际写入、刷新后才确认，避免慢管道阻塞 Tokio 调度。
pub(super) async fn deliver(
    control: &CommandControl,
    stdout: Destination,
    stderr: Destination,
    scope: Option<SharedAccountGuard>,
    local: bool,
    render: impl FnOnce(&mut OutputWriter, &mut OutputWriter) -> i32 + Send + 'static,
) -> Result<i32, ()> {
    let (mut out, out_reader) = bounded_output(control.clone());
    let (mut err, err_reader) = bounded_output(control.clone());
    out.bind_shared_account(scope.clone());
    err.bind_shared_account(scope.clone());
    let producer = tokio::task::spawn_blocking(move || render(&mut out, &mut err));
    let output = tokio::task::spawn_blocking(move || stdout.drain(out_reader));
    let diag = tokio::task::spawn_blocking(move || stderr.drain(err_reader));
    let done = async {
        match tokio::join!(producer, output, diag) {
            (Ok(code), Ok(Ok(())), Ok(Ok(()))) => {
                // 空流也会在最后一块确认之后刷新，刷新期间可能有其他进程切号。
                if let Some(guard) = scope
                    && !matches!(
                        tokio::task::spawn_blocking(move || guard.check()).await,
                        Ok(Ok(()))
                    )
                {
                    return Err(());
                }
                Ok(code)
            }
            _ => Err(()),
        }
    };
    tokio::pin!(done);
    let code = tokio::select! {
        code = &mut done => code,
        _ = control.run(std::future::pending::<()>()) => {
            tokio::time::timeout(Duration::from_secs(2), done).await.unwrap_or(Err(()))
        }
    };
    match control.check() {
        Ok(()) => code,
        Err(StopReason::Deadline) if !local => Ok(5),
        Err(StopReason::Deadline | StopReason::Cancelled) => Err(()),
    }
}
