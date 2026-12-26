//! 双路线聚合认证 dispatcher。

use std::io::{BufRead, Write};

use ubaa_core::facade::{DualLoginInput, LoginReadiness, SafeError, SecretValue};
use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaClient};
use ubaa_core::facade::{Result, UbaaError};

use crate::command::args::{AuthArgs, AuthCommand, Cli, Command, LoginArgs};
use crate::command::io::exit_code::{ExitCode, safe_error_exit_code};
use crate::command::io::human::{redacted_profile, write_profile};
use crate::command::io::input::{
    invalid_input, prompt_line, read_secret_line, read_username_stdin, write_json,
};
use crate::command::io::render::render_startup_error;
use crate::command::io::schema::{AggregateJsonEnvelope, CliFeature};

pub(crate) async fn execute_login<R: BufRead, E: Write>(
    cli: Cli,
    backend: &UbaaClient,
    input: &mut R,
    stderr: &mut E,
) -> AggregateResult {
    let json_mode = cli.json;
    let Command::Auth(AuthArgs {
        command: AuthCommand::Login(arguments),
    }) = cli.command
    else {
        return AggregateResult::Error(invalid_input("聚合登录必须先执行 auth login"));
    };
    let (username, password) = match read_dual_credentials(json_mode, &arguments, input, stderr) {
        Ok(credentials) => credentials,
        Err(error) => {
            return AggregateResult::Error(error);
        }
    };
    let mut outcome = match backend
        .login(DualLoginInput {
            username,
            password: SecretValue::new(password),
        })
        .await
    {
        Ok(outcome) => outcome,
        Err(error) => {
            return AggregateResult::Error(error);
        }
    };
    let registration = None;
    outcome.profile = outcome.profile.map(redacted_profile);
    AggregateResult::Auth {
        outcome: Box::new(outcome),
        registration,
    }
}

pub(crate) fn validate_login_arguments(json: bool, args: &LoginArgs) -> Result<()> {
    if args.username_stdin && args.username.is_some() {
        return Err(invalid_input("--username 与 --username-stdin 不能同时使用"));
    }
    if args
        .username
        .as_ref()
        .is_some_and(|name| name.trim().is_empty())
    {
        return Err(invalid_input("用户名不能为空"));
    }
    if json && args.username.is_none() && !args.username_stdin {
        return Err(invalid_input("JSON 模式必须提供 --username"));
    }
    if json && !args.password_stdin {
        return Err(invalid_input("JSON 模式必须提供 --password-stdin"));
    }
    Ok(())
}

pub(crate) fn read_dual_credentials<R: BufRead, E: Write>(
    json_mode: bool,
    arguments: &LoginArgs,
    input: &mut R,
    stderr: &mut E,
) -> Result<(String, String)> {
    validate_login_arguments(json_mode, arguments)?;
    let username = if arguments.username_stdin {
        if arguments.username.is_some() {
            return Err(invalid_input("--username 与 --username-stdin 不能同时使用"));
        }
        read_username_stdin(input)?
    } else {
        match arguments.username.as_deref() {
            Some(username) if !username.trim().is_empty() => username.to_owned(),
            Some(_) => return Err(invalid_input("用户名不能为空")),
            None if json_mode => return Err(invalid_input("JSON 模式必须提供 --username")),
            None => prompt_line(input, stderr, "用户名：")?,
        }
    };
    let password = if arguments.password_stdin {
        read_secret_line(input, "标准输入中缺少密码")?
    } else if json_mode {
        return Err(invalid_input("JSON 模式必须提供 --password-stdin"));
    } else {
        prompt_line(input, stderr, "密码：")?
    };
    Ok((username, password))
}

#[derive(serde::Serialize, schemars::JsonSchema)]
#[serde(rename_all = "camelCase")]
pub(crate) struct AggregateAuthOutput {
    #[serde(flatten)]
    envelope: AggregateJsonEnvelope<ubaa_core::facade::LoginOutcome>,
    #[serde(skip_serializing_if = "Option::is_none")]
    agenda_registration: Option<AgendaRegistrationStatus>,
}

#[derive(serde::Serialize, schemars::JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case")]
enum AgendaRegistrationStatus {
    Ready,
    Failed { error: RegistrationError },
}

#[derive(serde::Serialize, schemars::JsonSchema)]
struct RegistrationError {
    code: crate::command::agenda::LocalError,
    message: &'static str,
    retryable: bool,
}

fn render_dual_outcome<O: Write, E: Write>(
    json_mode: bool,
    outcome: ubaa_core::facade::LoginOutcome,
    stdout: &mut O,
    stderr: &mut E,
    registration: Option<std::result::Result<(), crate::command::agenda::LocalError>>,
) -> i32 {
    let error = aggregate_error(&outcome);
    let exit_code = registration
        .as_ref()
        .and_then(|r| r.as_ref().err())
        .map_or_else(
            || aggregate_exit_code(&outcome, error.as_ref()),
            |error| error.exit(),
        );
    if json_mode {
        let envelope = match error {
            Some(error) => AggregateJsonEnvelope::auth_failure(outcome, error),
            None => AggregateJsonEnvelope::auth_success(outcome),
        };
        let envelope = match envelope {
            Ok(envelope) => envelope,
            Err(error) => {
                return render_startup_error(true, CliFeature::Auth, error, stdout, stderr);
            }
        };
        let agenda_registration = registration.map(|result| match result {
            Ok(()) => AgendaRegistrationStatus::Ready,
            Err(code) => AgendaRegistrationStatus::Failed {
                error: RegistrationError {
                    code,
                    message: code.message(),
                    retryable: false,
                },
            },
        });
        let value = AggregateAuthOutput {
            envelope,
            agenda_registration,
        };
        if write_json(stdout, &value).is_err() {
            return 7;
        }
    } else {
        for route in &outcome.routes {
            if writeln!(stdout, "{:?}: {:?}", route.route, route.state).is_err() {
                return 7;
            }
        }
        if outcome
            .profile
            .as_ref()
            .is_some_and(|profile| write_profile(stdout, profile).is_err())
        {
            return ExitCode::Internal as i32;
        }
        if let Some(error) = error
            && writeln!(stderr, "错误：{}", error.message).is_err()
        {
            return 7;
        }
        if let Some(result) = registration {
            match result {
                Ok(()) => {
                    if writeln!(stdout, "本机日程账号已登记。").is_err() {
                        return 7;
                    }
                }
                Err(error) => {
                    if writeln!(
                        stderr,
                        "学校认证已完成，本机日程登记失败：{}",
                        error.message()
                    )
                    .is_err()
                    {
                        return 7;
                    }
                }
            }
        }
    }
    exit_code
}

fn aggregate_error(outcome: &ubaa_core::facade::LoginOutcome) -> Option<SafeError> {
    if outcome.readiness == LoginReadiness::NoneReady {
        Some(
            outcome
                .routes
                .iter()
                .find_map(|route| route.error.clone())
                .unwrap_or_else(|| SafeError {
                    context: None,
                    diagnostic: None,
                    code: ErrorCode::InternalError,
                    kind: ErrorKind::Internal,
                    retryable: false,
                    message: "没有认证路线成功建立会话".into(),
                }),
        )
    } else {
        None
    }
}

fn aggregate_exit_code(
    outcome: &ubaa_core::facade::LoginOutcome,
    error: Option<&SafeError>,
) -> i32 {
    if outcome.readiness == LoginReadiness::NoneReady {
        error.map_or(ExitCode::Internal as i32, safe_error_exit_code)
    } else {
        ExitCode::Success as i32
    }
}

fn render_aggregate_input_error<O: Write, E: Write>(
    json_mode: bool,
    error: UbaaError,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    render_startup_error(json_mode, CliFeature::Auth, error, stdout, stderr)
}

pub(crate) enum AggregateResult {
    Auth {
        outcome: Box<ubaa_core::facade::LoginOutcome>,
        registration: Option<std::result::Result<(), crate::command::agenda::LocalError>>,
    },
    Logout {
        result: Result<()>,
    },
    Error(UbaaError),
}
impl AggregateResult {
    pub(crate) fn render(
        self,
        json: bool,
        stdout: &mut impl Write,
        stderr: &mut impl Write,
    ) -> i32 {
        match self {
            Self::Auth {
                outcome,
                registration,
            } => render_dual_outcome(json, *outcome, stdout, stderr, registration),
            Self::Error(error) => render_aggregate_input_error(json, error, stdout, stderr),
            Self::Logout { result } => match result {
                Ok(()) => {
                    let result = if json {
                        write_json(stdout, &AggregateJsonEnvelope::logout_success())
                    } else {
                        writeln!(stdout, "已退出登录。")
                    };
                    if result.is_err() { 7 } else { 0 }
                }
                Err(error) => render_aggregate_input_error(json, error, stdout, stderr),
            },
        }
    }
}
pub(crate) async fn execute_auth(
    cli: Cli,
    backend: &UbaaClient,
    input: &mut impl BufRead,
) -> AggregateResult {
    match cli.command {
        Command::Auth(AuthArgs {
            command: AuthCommand::Login(_),
        }) => execute_login(cli, backend, input, &mut std::io::sink()).await,
        Command::Auth(AuthArgs {
            command: AuthCommand::Status,
        }) => match backend.auth_status().await {
            Ok(mut outcome) => {
                outcome.profile = outcome.profile.map(redacted_profile);
                AggregateResult::Auth {
                    outcome: Box::new(outcome),
                    registration: None,
                }
            }
            Err(error) => AggregateResult::Error(error),
        },
        Command::Auth(AuthArgs {
            command: AuthCommand::Logout { .. },
        }) => AggregateResult::Logout {
            result: backend.logout_and_wait().await,
        },
        _ => AggregateResult::Error(invalid_input("聚合认证入口只接受 auth 命令")),
    }
}
