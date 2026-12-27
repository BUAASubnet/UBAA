use crate::command::{
    CommandClass, CommandControl, CommandPlan, PreparedCommand, ResultHandle, StopReason,
    agenda::{LocalError, SharedAgendaResult, sync::AgendaSyncCommandResult},
};
use crate::{
    input,
    output::{self, Destination},
};
use std::{
    ffi::OsString,
    future::Future,
    io::{self, BufRead, Write},
    sync::{Arc, Mutex},
};
use ubaa_core::facade::{AccountFence, ErrorCode, ErrorKind, UbaaError, bhpan::BhpanTransfer};

/// 一次命令的全部执行资源。命令共用同一客户端、控制柄和传输槽。
pub struct Request {
    pub plan: CommandPlan,
    pub prepared: PreparedCommand,
    pub control: CommandControl,
    pub transfer: Arc<Mutex<Option<BhpanTransfer>>>,
}

/// 账号层只返回类型化结果，不直接操作标准流。
pub enum Outcome {
    Command(ResultHandle),
    MailAuth(crate::command::mail::MailAuthOutput),
    Agenda(Box<SharedAgendaResult>),
    AgendaSync(AgendaSyncCommandResult),
    LocalError(LocalError),
    Error(UbaaError),
}

/// 需要固定账号的输出绑定执行时的守卫，交付时不重新选择账号。
pub struct Delivery {
    pub outcome: Outcome,
    pub scope: Option<AccountFence>,
}
impl Delivery {
    #[must_use]
    pub fn new(outcome: Outcome) -> Self {
        Self {
            outcome,
            scope: None,
        }
    }
}

/// 每次调用独占一组输入输出。注入的输入流不改变系统终端设置。
pub struct Streams {
    input: Box<dyn BufRead + Send>,
    terminal: bool,
    stdout: Destination,
    stderr: Destination,
}
impl Streams {
    pub fn new(
        input: impl BufRead + Send + 'static,
        stdout: impl Write + Send + 'static,
        stderr: impl Write + Send + 'static,
    ) -> Self {
        Self {
            input: Box::new(input),
            terminal: false,
            stdout: Destination::new(stdout),
            stderr: Destination::new(stderr),
        }
    }
    #[must_use]
    pub fn stdio() -> Self {
        use io::IsTerminal;
        let mut streams = Self::new(io::BufReader::new(io::stdin()), io::stdout(), io::stderr());
        streams.terminal = io::stdin().is_terminal();
        streams
    }
}

pub(super) fn internal(message: &'static str) -> UbaaError {
    UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        false,
        message,
    )
}

/// `argv` 含程序名。调用者在进程启动时建立总期限，并用同一控制柄通知取消。
/// 帮助、版本和输入错误不调用 `execute`。回调负责账号绑定及业务，返回后只交付一次。
pub async fn run_with<F: Future<Output = Delivery>>(
    argv: Vec<OsString>,
    control: CommandControl,
    streams: Streams,
    execute: impl FnOnce(Request) -> F,
) -> i32 {
    run_once(parse(argv), control, streams, execute)
        .await
        .map_or(7, |(code, _)| code)
}

type Parsed = Result<CommandPlan, (crate::command::runtime::ParseFailure, bool)>;

pub(super) fn parse(mut argv: Vec<OsString>) -> Parsed {
    if argv.len() == 1 {
        argv.push("--help".into());
    }
    let root_help = matches!(argv.as_slice(), [_, flag] if flag == "--help" || flag == "-h");
    crate::command::parse(argv).map_err(|error| (error, root_help))
}

// 只有两条标准流均已交付才允许启动安装级收尾，业务退出码 7 与断管必须区分。
pub(super) async fn run_once<F: Future<Output = Delivery>>(
    parsed: Parsed,
    control: CommandControl,
    streams: Streams,
    execute: impl FnOnce(Request) -> F,
) -> Result<(i32, Option<std::path::PathBuf>), ()> {
    let Streams {
        input,
        terminal,
        stdout,
        stderr,
    } = streams;
    let plan = match parsed {
        Ok(plan) => plan,
        Err((early, root_help)) => {
            return output::deliver(&control, stdout, stderr, None, false, move |out, err| {
                let code = early.render(out, err);
                if root_help && code == 0 && writeln!(out, "\n{}", crate::mcp::HELP).is_err() {
                    return 7;
                }
                code
            })
            .await
            .map(|code| (code, None));
        }
    };
    if matches!(plan.cli().command, crate::command::Command::Schema) {
        return output::deliver(&control, stdout, stderr, None, true, |out, _| {
            let schema = crate::command::cli_json_schema();
            if writeln!(out, "{schema:#}").is_ok() {
                0
            } else {
                7
            }
        })
        .await
        .map(|code| (code, None));
    }
    let requirements = plan.requirements();
    let local = requirements.class == CommandClass::Local;
    let transfer = Arc::new(Mutex::new(None));
    let mut dispatched = false;
    let work = async {
        let prepared = match input::prepare(plan.clone(), &control, input, terminal, &stderr).await
        {
            Ok(input) => input,
            Err(error) => return Ok(Delivery::new(Outcome::Error(error))),
        };
        control.check().map_err(|_| ())?;
        dispatched = true;
        let request = Request {
            plan: plan.clone(),
            prepared,
            control: control.clone(),
            transfer: transfer.clone(),
        };
        let work = execute(request);
        if requirements.has_transfer {
            output::with_progress(work, &transfer, &stderr).await
        } else {
            Ok(work.await)
        }
    };
    let delivery = match control.run(work).await {
        Ok(Ok(result)) => result,
        failure => {
            if let Some(active) = transfer
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .as_ref()
            {
                active.cancel();
            }
            let Err(reason) = failure else {
                control.cancel();
                return Err(());
            };
            let message = if dispatched && requirements.class == CommandClass::SchoolWrite {
                format!(
                    "{}，学校写入可能已经发送，请先只读核对，禁止自动重试",
                    reason.message()
                )
            } else {
                reason.message().to_owned()
            };
            let (code, kind) = match reason {
                StopReason::Deadline => (ErrorCode::Timeout, ErrorKind::Network),
                StopReason::Cancelled => (ErrorCode::InternalError, ErrorKind::Internal),
            };
            Delivery::new(Outcome::Error(UbaaError::new(code, kind, false, message)))
        }
    };
    let render_control = control.clone();
    output::deliver(
        &control,
        stdout,
        stderr,
        delivery.scope,
        local,
        move |out, err| output::render(delivery.outcome, &plan, &render_control, out, err),
    )
    .await
    .map(|code| (code, requirements.config_dir))
}
