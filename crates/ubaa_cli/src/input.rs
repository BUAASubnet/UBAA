use crate::command::mail::{MailAuth, MailCommand};
use crate::command::{
    AuthArgs, AuthCommand, Command, CommandControl, CommandPlan, PreparedCommand, prepare_input,
};
use crate::{output::Destination, runtime::internal, terminal::Echo};
use std::io::{BufRead, Cursor, Read};
use ubaa_core::facade::{Result, UbaaError};
use zeroize::Zeroizing;

const LIMIT: u64 = 1_048_576;
type Reader = Box<dyn BufRead + Send>;

async fn read(mut input: Reader, line: bool, limit: u64) -> Result<(Reader, Zeroizing<Vec<u8>>)> {
    tokio::task::spawn_blocking(move || {
        let mut bytes = Zeroizing::new(Vec::new());
        let mut part = (&mut input).take(limit + 1);
        let n = if line {
            part.read_until(b'\n', &mut bytes)
        } else {
            part.read_to_end(&mut bytes)
        }
        .map_err(|_| internal("无法读取命令输入"))?;
        if n as u64 > limit {
            return Err(UbaaError::invalid_input("命令输入过大"));
        }
        Ok((input, bytes))
    })
    .await
    .map_err(|_| internal("无法读取命令输入"))?
}

async fn line(
    input: Reader,
    prompt: &str,
    secret: bool,
    limit: u64,
    stderr: &Destination,
) -> Result<(Reader, Zeroizing<Vec<u8>>)> {
    // 回显守卫留在可取消的任务中，阻塞读取即使尚未返回也能恢复终端。
    let echo = if secret {
        Some(Echo::hide().map_err(|_| internal("无法关闭终端回显"))?)
    } else {
        None
    };
    if !prompt.is_empty() {
        stderr
            .message(prompt.to_owned())
            .await
            .map_err(|()| internal("无法写入提示"))?;
    }
    let result = read(input, true, limit).await;
    if let Some(echo) = echo {
        echo.restore().map_err(|_| internal("无法恢复终端回显"))?;
        stderr
            .message("\n".into())
            .await
            .map_err(|()| internal("无法写入提示"))?;
    }
    result
}

pub(super) async fn prepare(
    plan: CommandPlan,
    control: &CommandControl,
    mut input: Reader,
    terminal: bool,
    stderr: &Destination,
) -> Result<PreparedCommand> {
    let plan = tokio::task::spawn_blocking(move || {
        plan.validate_configuration()?;
        plan.validate_local_arguments()?;
        Ok::<_, UbaaError>(plan)
    })
    .await
    .map_err(|_| internal("无法验证命令参数"))??;
    let mut bytes = Zeroizing::new(Vec::new());
    if let Command::Auth(AuthArgs {
        command: AuthCommand::Login(args),
    }) = &plan.cli().command
    {
        if args.username_stdin || args.username.is_none() {
            let prompt = if args.username_stdin {
                ""
            } else {
                "用户名："
            };
            (input, bytes) = line(input, prompt, false, LIMIT, stderr).await?;
            if std::str::from_utf8(&bytes).map_or(true, |s| s.trim().is_empty()) {
                return Err(UbaaError::invalid_input("用户名不能为空且必须为 UTF-8"));
            }
        }
        let prompt = if args.password_stdin { "" } else { "密码：" };
        let (_, password) = line(input, prompt, terminal, LIMIT, stderr).await?;
        bytes.extend_from_slice(&password);
    } else if let Command::Mail(MailCommand::Auth {
        command: MailAuth::Set { password_stdin, .. },
    }) = &plan.cli().command
    {
        if !terminal && !password_stdin {
            return Err(UbaaError::invalid_input(
                "非交互环境请使用 --password-stdin",
            ));
        }
        let prompt = if *password_stdin {
            ""
        } else {
            "邮箱客户端专用密码："
        };
        (_, bytes) = line(input, prompt, terminal, 4096, stderr).await?;
    } else if matches!(&plan.cli().command,Command::Bhpan(args) if args.command.password_stdin()) {
        (_, bytes) = line(input, "", terminal, 4096, stderr).await?;
    } else if plan.requirements().stdin {
        (_, bytes) = read(input, false, LIMIT).await?;
    }
    let control = control.clone();
    tokio::task::spawn_blocking(move || {
        prepare_input(plan, &mut Cursor::new(bytes.as_slice()), &control)
    })
    .await
    .map_err(|_| internal("无法准备命令输入"))?
}
