use crate::{
    app_service,
    command::{
        self, CommandControl, StopReason,
        io::schema::{CliJsonEnvelope, OpSchemaEntry},
    },
    input, mcp,
    ops::{self, OpError, OpKind, OpSpec, OperationContext},
    output::{self, Destination},
    session::{self, Session},
};
use clap::{
    ArgMatches,
    error::{ContextKind, ErrorKind},
};
use std::{
    ffi::OsString,
    io::{self, BufRead, Write},
    path::PathBuf,
    sync::{Arc, OnceLock},
    time::{Duration, Instant},
};
use ubaa_core::facade::app_service::ConfirmedAccount;

/// 每次调用独占一组输入输出。注入的输入流不改变系统终端设置。
pub struct Streams {
    input: Box<dyn BufRead + Send>,
    terminal: bool,
    pub(crate) interactive: bool,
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
            interactive: false,
            stdout: Destination::new(stdout),
            stderr: Destination::new(stderr),
        }
    }
    #[must_use]
    pub fn stdio() -> Self {
        use io::IsTerminal;
        // StdinLock 不实现 Send，Streams 需跨异步任务持有 BufRead + Send。
        #[expect(clippy::bufreader_stdin)]
        let mut streams = Self::new(io::BufReader::new(io::stdin()), io::stdout(), io::stderr());
        streams.terminal = io::stdin().is_terminal();
        streams.interactive = streams.terminal && io::stderr().is_terminal();
        streams
    }
}

enum Action {
    Print(String),
    Schema(Option<&'static OpSpec>),
    Serve,
    Operation(&'static OpSpec, ArgMatches),
    Invalid(&'static str, OpError),
}

pub(super) struct Parsed {
    json: bool,
    root: Option<PathBuf>,
    action: Action,
}

fn leaf(mut args: ArgMatches) -> (Vec<String>, ArgMatches) {
    let mut path = Vec::new();
    while let Some((name, next)) = args.remove_subcommand() {
        path.push(name);
        args = next;
    }
    (path, args)
}
fn operation(path: &[String]) -> Option<&'static OpSpec> {
    ops::catalog().iter().find(|spec| spec.cli_path == path)
}

pub(super) fn parse(mut words: Vec<OsString>) -> Parsed {
    if words.len() == 1 {
        words.push("--help".into());
    }
    let mut args = match command::cli().try_get_matches_from(&words) {
        Ok(args) => args,
        Err(e) if matches!(e.kind(), ErrorKind::DisplayHelp | ErrorKind::DisplayVersion) => {
            return Parsed {
                json: false,
                root: None,
                action: Action::Print(e.to_string()),
            };
        }
        Err(e) => {
            // Clap 的原始错误可能包含密码、内联 JSON 或未识别的参数值。
            let path = command::cli()
                .ignore_errors(true)
                .try_get_matches_from(&words)
                .map_or_else(|_| Vec::new(), |m| leaf(m).0);
            let op = operation(&path).map_or("cli", |s| s.id);
            let message = match e.kind() {
                ErrorKind::ArgumentConflict => "参数重复或相互冲突，请查看 --help".into(),
                ErrorKind::InvalidValue | ErrorKind::ValueValidation => {
                    let field = e
                        .get(ContextKind::InvalidArg)
                        .map_or_else(String::new, ToString::to_string);
                    format!("参数 {field} 的值无效，请查看 --help 中的类型和可选值")
                }
                _ => "命令或参数无效，请使用 --help 查看用法".into(),
            };
            return Parsed {
                json: words.iter().any(|a| a == "--json"),
                root: None,
                action: Action::Invalid(op, OpError::invalid(&message)),
            };
        }
    };
    let json = args.get_flag("json");
    let root = args.remove_one::<PathBuf>("config-dir");
    let (path, mut args) = leaf(args);
    let action = if root.as_ref().is_some_and(|p| !p.is_absolute()) {
        Action::Invalid(
            operation(&path).map_or("cli", |s| s.id),
            OpError::invalid("--config-dir 必须是绝对路径"),
        )
    } else if path == ["schema"] {
        match args.remove_one::<String>("OP_ID") {
            None => Action::Schema(None),
            Some(id) => match ops::find_by_id(&id).or_else(|| ops::find_by_mcp_name(&id)) {
                Some(spec) => Action::Schema(Some(spec)),
                None => Action::Invalid("schema", OpError::invalid("未知操作 ID 或 MCP 工具名")),
            },
        }
    } else if path == ["mcp", "serve"] {
        Action::Serve
    } else if let Some(spec) = operation(&path) {
        Action::Operation(spec, args)
    } else {
        Action::Invalid("cli", OpError::invalid("缺少操作名称"))
    };
    Parsed { json, root, action }
}

fn schema(out: &mut impl Write, spec: Option<&OpSpec>) -> io::Result<()> {
    match spec {
        Some(spec) => serde_json::to_writer_pretty(&mut *out, &OpSchemaEntry::from(spec))?,
        None => serde_json::to_writer_pretty(&mut *out, &command::cli_json_schema())?,
    }
    writeln!(out)
}

type Init = Result<OperationContext, session::Error>;

pub(super) async fn run_once<F: Future<Output = Init>>(
    parsed: Parsed,
    control: CommandControl,
    streams: Streams,
    open: impl FnOnce(Option<PathBuf>) -> F,
    telemetry: Option<&mut app_service::CommandTelemetry>,
) -> Result<(i32, Option<PathBuf>), ()> {
    let Parsed { json, root, action } = parsed;
    let Streams {
        input,
        terminal,
        interactive,
        stdout,
        stderr,
    } = streams;
    let delivery = Arc::new(OnceLock::new());
    let (op, result) = match action {
        Action::Serve => {
            let code = tokio::select! {
                code=mcp::desktop(root) => code,
                ()=control.cancelled()=>7,
            };
            return Ok((code, None));
        }
        Action::Print(text) => {
            return output::deliver(&control, stdout, stderr, None, move |out, _| {
                if write!(out, "{text}").is_ok() { 0 } else { 7 }
            })
            .await
            .map(|code| (code, None));
        }
        Action::Schema(spec) => {
            return output::deliver(&control, stdout, stderr, None, move |out, _| {
                if schema(out, spec).is_ok() { 0 } else { 7 }
            })
            .await
            .map(|code| (code, None));
        }
        Action::Invalid(op, error) => (op, Err(error)),
        Action::Operation(spec, args) => {
            let started = Instant::now();
            let prepare = async {
                let (data, reader, passphrase) =
                    input::prepare(spec, args, input, terminal, &stderr).await?;
                let mut ctx = open(root.clone()).await?;
                ctx.passphrase = passphrase.map(Arc::new);
                if interactive && spec.id == "auth.login" {
                    ctx.login_prompt =
                        Some(Arc::new(std::sync::Mutex::new(Some(input::LoginPrompt {
                            reader,
                            stderr: stderr.clone(),
                        }))));
                }
                Ok::<_, OpError>((
                    ctx.with_control(control.clone())
                        .with_delivery(delivery.clone()),
                    data,
                ))
            };
            // 调度器自行处理在途写入的停止原因，外层取消不能覆盖结果未知。
            let result = match control.run(prepare).await {
                Ok(Ok((ctx, data))) => ops::dispatch_json(Arc::new(ctx), spec.id, data).await,
                Ok(Err(e)) => Err(e),
                Err(reason) => Err(reason.into()),
            };
            if let Some(telemetry) = telemetry {
                telemetry.events = app_service::operation_events(spec, &result, started.elapsed());
                if result.as_ref().is_ok_and(|r| r.partial_error.is_none())
                    && matches!(spec.kind, OpKind::Auth | OpKind::SchoolWrite)
                    && let Some(session) = delivery.get()
                    && let (Some(guard), Some(owner)) = (session.guard(), session.username())
                {
                    telemetry.account = Some(ConfirmedAccount::from_bound_account(
                        guard,
                        owner.to_owned(),
                    ));
                }
            }
            (spec.id, result)
        }
    };
    let scope = delivery
        .get()
        .filter(|_| result.is_ok())
        .and_then(Session::guard);
    let (envelope, code) = CliJsonEnvelope::new(op, result);
    output::deliver(&control, stdout, stderr, scope, move |out, err| {
        if output::render(&envelope, json, out, err).is_ok() {
            code
        } else {
            7
        }
    })
    .await
    .map(|code| (code, root))
}

/// 仅在操作参数就绪后调用上下文工厂。argv 包含程序名。
pub async fn run_with<F: Future<Output = Init>>(
    words: Vec<OsString>,
    control: CommandControl,
    streams: Streams,
    open: impl FnOnce(Option<PathBuf>) -> F,
) -> i32 {
    run_once(parse(words), control, streams, open, None)
        .await
        .map_or(7, |(code, _)| code)
}

/// 桌面命令共用进程期限。仅在操作输出交付后启动安装级收尾。
pub async fn run_desktop(words: Vec<OsString>, control: CommandControl, streams: Streams) -> i32 {
    let parsed = parse(words);
    let Action::Operation(spec, _) = &parsed.action else {
        return run_once(parsed, control, streams, |_| async { unreachable!() }, None)
            .await
            .map_or(7, |(code, _)| code);
    };
    let local = !spec.kind.is_open_world();
    let offline_status = spec.id == "sync.status";
    let execution = control.clone();
    let mut command = tokio::spawn(async move {
        let mut telemetry = app_service::CommandTelemetry::default();
        let gate = execution.clone();
        let result = run_once(
            parsed,
            execution.clone(),
            streams,
            move |root| async move {
                Session::desktop(root.as_deref(), move || gate.check().is_ok())
                    .await
                    .map(OperationContext::new)
            },
            Some(&mut telemetry),
        )
        .await;
        if offline_status {
            return result.map_or(7, |(code, _)| code);
        }
        app_service::after_output(&execution, result, |root, deadline| {
            app_service::upload(root, telemetry, execution.clone(), deadline)
        })
        .await
    });
    tokio::select! {
        result = &mut command => result.unwrap_or(7),
        stopped = control.run(std::future::pending::<()>()) => {
            let fallback = if !local && stopped == Err(StopReason::Deadline) { 5 } else { 7 };
            tokio::time::timeout(Duration::from_secs(2), &mut command)
                .await.map_or_else(|_| {command.abort(); fallback}, |result| result.unwrap_or(7))
        }
    }
}
