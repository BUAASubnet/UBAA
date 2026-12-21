use std::io;
use ubaa_cli::command::CommandControl;
use ubaa_cli::{Streams, mcp, run_desktop};

#[cfg(unix)]
fn signals() -> io::Result<impl Future<Output = ()>> {
    use tokio::signal::unix::{SignalKind, signal};
    let mut interrupt = signal(SignalKind::interrupt())?;
    let mut terminate = signal(SignalKind::terminate())?;
    Ok(async move {
        tokio::select! {
            _ = interrupt.recv() => {},
            _ = terminate.recv() => {},
        }
    })
}
#[cfg(windows)]
fn signals() -> io::Result<impl Future<Output = ()>> {
    use tokio::signal::windows;
    let mut interrupt = windows::ctrl_c()?;
    let mut stop = windows::ctrl_break()?;
    let mut close = windows::ctrl_close()?;
    Ok(async move {
        tokio::select! {
            _ = interrupt.recv() => {},
            _ = stop.recv() => {},
            _ = close.recv() => {},
        }
    })
}

async fn run(control: CommandControl) -> io::Result<i32> {
    let signal = signals()?;
    let argv: Vec<_> = std::env::args_os().collect();
    let service = match argv.as_slice() {
        [_, name, words @ ..] if name == "mcp" => Some((None, words)),
        [_, flag, root, name, words @ ..] if flag == "--config-dir" && name == "mcp" => {
            Some((Some(std::path::Path::new(root)), words))
        }
        _ => None,
    };
    if let Some((root, words)) = service {
        return tokio::select! {
            result = mcp::run(words, root) => result,
            () = signal => Ok(7),
        };
    }
    let command = run_desktop(argv, control.clone(), Streams::stdio());
    tokio::pin!(command);
    Ok(tokio::select! {
        result = &mut command => result,
        () = signal => {
            control.cancel();
            command.await
        }
    })
}
fn main() -> std::process::ExitCode {
    let control = CommandControl::default();
    let result = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .and_then(|runtime| {
            let result = runtime.block_on(run(control));
            // 被取消的管道读取可能仍在系统调用中，进程退出不等待对端关闭。
            runtime.shutdown_background();
            result
        });
    let code = result.unwrap_or_else(|_| {
        let _ = std::io::Write::write_all(&mut io::stderr(), "命令运行环境不可用\n".as_bytes());
        7
    });
    std::process::ExitCode::from(u8::try_from(code).unwrap_or(7))
}
