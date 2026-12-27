use super::{CommandClass, CommandControl, CommandPlan, RecoveryTarget, StopReason};
use crate::command::CliFeature;
use crate::command::io::{render::render_routed_result, schema::CommandOutput};
use std::io::{BufRead, Cursor, Write};
use std::sync::Mutex;
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, ErrorKind, RoutedError, RoutedResult, UbaaError,
};
use ubaa_core::facade::{UbaaClient, bhpan::BhpanTransfer};

/// 输入快照在尝试之间保持不变，不包含可重放的写资格。
#[derive(Clone)]
pub struct PreparedCommand {
    pub(crate) plan: CommandPlan,
    pub(crate) input: zeroize::Zeroizing<Vec<u8>>,
    bhpan_input: Option<crate::command::bhpan::BhpanPreparedInput>,
    ygdk_request: Option<ubaa_core::facade::YgdkClockinSubmitRequest>,
}
/// 保留 typed 执行结果，调用者不能构造成功正文。
pub struct ResultHandle {
    json: bool,
    feature: CliFeature,
    result: RoutedResult<CommandOutput>,
    stop: Option<StopReason>,
    extra: Option<ExtraResult>,
    school_write: bool,
}
enum ExtraResult {
    Auth(Box<crate::command::execute::aggregate::AggregateResult>),
}
/// 单次尝试的结果。仅只读命令可报告认证过期或共享状态变化。
pub enum AttemptOutcome {
    Completed(ResultHandle),
    AuthExpired {
        target: RecoveryTarget,
        route: ConnectionMode,
        result: ResultHandle,
    },
    SharedStateChanged {
        target: RecoveryTarget,
        result: ResultHandle,
    },
}
impl AttemptOutcome {
    #[must_use]
    pub fn into_result(self) -> ResultHandle {
        match self {
            Self::Completed(r)
            | Self::AuthExpired { result: r, .. }
            | Self::SharedStateChanged { result: r, .. } => r,
        }
    }
}
impl ResultHandle {
    #[must_use]
    pub fn authentication_succeeded(&self) -> bool {
        matches!(&self.extra,Some(ExtraResult::Auth(value)) if matches!(value.as_ref(),crate::command::execute::aggregate::AggregateResult::Auth{outcome,..} if outcome.readiness!=ubaa_core::facade::LoginReadiness::NoneReady))
    }
    #[must_use]
    pub fn registration_succeeded(mut self) -> Self {
        if let Some(ExtraResult::Auth(value)) = &mut self.extra
            && let crate::command::execute::aggregate::AggregateResult::Auth {
                registration, ..
            } = value.as_mut()
        {
            *registration = Some(Ok(()));
        }
        self
    }
    /// 恢复失败保留原命令与已知路线，只替换错误结果，不交付原正文。
    #[must_use]
    pub fn replace_error(mut self, error: UbaaError) -> Self {
        let resolution = match &self.result {
            Ok(value) => Some(value.resolution),
            Err(error) => error.resolution,
        };
        self.result = Err(RoutedError { error, resolution });
        self.extra = None;
        self
    }
    #[must_use]
    pub fn registration_failed(mut self) -> Self {
        if let Some(ExtraResult::Auth(value)) = &mut self.extra
            && let crate::command::execute::aggregate::AggregateResult::Auth {
                registration, ..
            } = value.as_mut()
        {
            *registration = Some(Err(crate::command::agenda::LocalError::MaterialUnavailable));
        }
        self
    }
    /// 交付开始后失败仅停止后续输出，不追加第二个 JSON 或重跑业务。
    pub fn render_bounded(
        self,
        control: &CommandControl,
        stdout: &mut super::OutputWriter,
        stderr: &mut super::OutputWriter,
    ) -> i32 {
        let stop = self.stop.or_else(|| control.check().err());
        let cleanup = control.cleanup();
        if stop.is_some()
            && (stdout.begin_cleanup(&cleanup).is_err() || stderr.begin_cleanup(&cleanup).is_err())
        {
            return 7;
        }
        self.render_with_stop(control, stop, stdout, stderr)
    }
    pub fn render(
        self,
        control: &CommandControl,
        stdout: &mut impl Write,
        stderr: &mut impl Write,
    ) -> i32 {
        let stop = self.stop.or_else(|| control.check().err());
        self.render_with_stop(control, stop, stdout, stderr)
    }
    fn render_with_stop(
        self,
        control: &CommandControl,
        stop: Option<StopReason>,
        stdout: &mut impl Write,
        stderr: &mut impl Write,
    ) -> i32 {
        if let Some(reason) = stop {
            if writeln!(stderr, "{}", reason.message()).is_err() {
                return 7;
            }
            let mut error = stop_error(reason);
            if self.school_write {
                error.message = format!(
                    "{}，学校写入可能已经发送，请先只读核对，禁止自动重试",
                    reason.message()
                );
            }

            return crate::command::render_startup_error(
                self.json,
                self.feature,
                error,
                stdout,
                stderr,
            );
        }
        let mut guarded_stdout = GuardedWriter {
            writer: stdout,
            control,
        };
        let mut guarded_stderr = GuardedWriter {
            writer: stderr,
            control,
        };
        let stdout = &mut guarded_stdout;
        let stderr = &mut guarded_stderr;
        let code = if let Some(extra) = self.extra {
            match extra {
                ExtraResult::Auth(result) => result.render(self.json, stdout, stderr),
            }
        } else {
            render_routed_result(self.json, self.feature, self.result, stdout, stderr)
        };
        let code = super::finish_output(code, stdout, stderr);
        match control.check() {
            Err(StopReason::Deadline) => 5,
            Err(StopReason::Cancelled) => 7,
            Ok(()) => code,
        }
    }
}
fn stop_error(reason: StopReason) -> UbaaError {
    UbaaError::new(
        if reason == StopReason::Deadline {
            ErrorCode::Timeout
        } else {
            ErrorCode::InternalError
        },
        if reason == StopReason::Deadline {
            ErrorKind::Network
        } else {
            ErrorKind::Internal
        },
        false,
        reason.message(),
    )
}
/// 按计划消费所需 stdin。help 与只读计划不读取输入，本机写入按具体操作读取快照。
/// 宿主必须提供受同一 control 约束的读取适配器，不能传无限阻塞的全局输入。
/// # Errors
/// 输入读取失败或命令停止。
pub fn prepare_input(
    plan: CommandPlan,
    input: &mut impl BufRead,
    control: &CommandControl,
) -> ubaa_core::facade::Result<PreparedCommand> {
    control.check().map_err(stop_error)?;
    let mut bytes = zeroize::Zeroizing::new(Vec::new());
    plan.validate_local_arguments()?;
    if let crate::command::Command::Auth(crate::command::AuthArgs {
        command: crate::command::AuthCommand::Login(args),
    }) = &plan.cli.command
    {
        let lines = usize::from(args.username_stdin || args.username.is_none()) + 1;
        for line in 0..lines {
            if line == 0 && args.username_stdin {
                let username = crate::command::io::input::read_username_stdin(input)?;
                bytes.extend_from_slice(username.as_bytes());
                bytes.push(b'\n');
            } else {
                input
                    .read_until(b'\n', &mut bytes)
                    .map_err(|_| crate::command::io::input::invalid_input("无法读取登录输入"))?;
            }
            control.check().map_err(stop_error)?;
        }
    } else if let crate::command::Command::Agenda(arguments) = &plan.cli.command {
        if !crate::command::agenda::confirmed(&arguments.command)
            && !matches!(
                arguments.command,
                crate::command::AgendaCommand::Clear { .. }
            )
        {
            return Err(crate::command::io::input::invalid_input(
                "修改本机日程需要 --confirm-local-write",
            ));
        }
        if let Some(path) = crate::command::agenda::input_path(&arguments.command) {
            use std::io::Read;
            if path == std::path::Path::new("-") {
                input.take(1_048_577).read_to_end(&mut bytes)
            } else {
                std::fs::File::open(path)
                    .and_then(|file| file.take(1_048_577).read_to_end(&mut bytes))
            }
            .map_err(|_| crate::command::io::input::invalid_input("无法读取本机日程输入"))?;
            if bytes.len() > 1_048_576 {
                return Err(crate::command::io::input::invalid_input("本机日程输入过大"));
            }
        }
    } else if matches!(&plan.cli.command, crate::command::Command::Bhpan(args) if args.command.password_stdin())
    {
        use std::io::Read;
        input
            .take(4097)
            .read_to_end(&mut bytes)
            .map_err(|_| crate::command::io::input::invalid_input("无法读取分享密码"))?;
    } else if plan.requirements().stdin {
        input
            .read_to_end(&mut bytes)
            .map_err(|_| crate::command::io::input::invalid_input("无法读取命令输入"))?;
    }
    let ygdk_request = validate_prepared_input(&plan, &bytes)?;
    control.check().map_err(stop_error)?;
    let bhpan_input = if let crate::command::Command::Bhpan(args) = &plan.cli.command {
        Some(crate::command::bhpan::BhpanPreparedInput::capture(
            args, &bytes,
        )?)
    } else {
        None
    };
    Ok(PreparedCommand {
        plan,
        input: bytes,
        bhpan_input,
        ygdk_request,
    })
}
fn validate_prepared_input(
    plan: &CommandPlan,
    bytes: &[u8],
) -> ubaa_core::facade::Result<Option<ubaa_core::facade::YgdkClockinSubmitRequest>> {
    match &plan.cli.command {
        crate::command::Command::Auth(crate::command::AuthArgs {
            command: crate::command::AuthCommand::Login(args),
        }) => {
            crate::command::execute::aggregate::read_dual_credentials(
                plan.cli.json,
                args,
                &mut Cursor::new(bytes),
                &mut std::io::sink(),
            )?;
        }
        crate::command::Command::Cgyy(crate::command::CgyyArgs {
            command: crate::command::CgyyCommand::Submit { .. },
        }) => {
            crate::command::io::input::read_cgyy_request_stdin(&mut Cursor::new(bytes))?;
        }
        crate::command::Command::Agenda(args) => {
            crate::command::agenda::validate_input(&args.command, bytes)
                .map_err(|error| crate::command::io::input::invalid_input(error.message()))?;
        }
        crate::command::Command::Ygdk(crate::command::YgdkArgs {
            command:
                crate::command::YgdkCommand::Submit {
                    classify_id,
                    item_id,
                    start_time,
                    end_time,
                    place,
                    photo,
                    share_to_square,
                    ..
                },
        }) => {
            return crate::command::io::input::build_ygdk_request(
                *classify_id,
                *item_id,
                start_time.clone(),
                end_time.clone(),
                place.clone(),
                photo,
                *share_to_square,
            )
            .map(Some);
        }
        _ => {}
    }
    Ok(None)
}
/// 执行一次完整聚合路由尝试；本函数不接触任何输出通道。
pub async fn execute_attempt(
    prepared: &PreparedCommand,
    client: &UbaaClient,
    control: &CommandControl,
    transfer: &Mutex<Option<BhpanTransfer>>,
) -> AttemptOutcome {
    outcome(
        prepared,
        control
            .run(Box::pin(run_prepared(prepared, client, control, transfer)))
            .await,
    )
}

pub(super) async fn run_prepared(
    prepared: &PreparedCommand,
    client: &UbaaClient,
    control: &CommandControl,
    transfer: &Mutex<Option<BhpanTransfer>>,
) -> RoutedResult<CommandOutput> {
    crate::command::execute::routed::execute_routed(
        prepared.plan.cli.clone(),
        client,
        control,
        transfer,
        &mut Cursor::new(prepared.input.as_slice()),
        prepared.ygdk_request.clone(),
        prepared.bhpan_input.clone(),
    )
    .await
}
pub(super) fn outcome(
    prepared: &PreparedCommand,
    result: Result<RoutedResult<CommandOutput>, StopReason>,
) -> AttemptOutcome {
    let stop = result.as_ref().err().copied();
    let result = result.unwrap_or_else(|reason| {
        Err(RoutedError {
            error: stop_error(reason),
            resolution: None,
        })
    });
    let requirements = prepared.plan.requirements();
    let recovery = (requirements.class == CommandClass::Readonly)
        .then_some(requirements.recovery_target)
        .flatten()
        .zip(
            result
                .as_ref()
                .err()
                .and_then(ubaa_core::facade::ReadFailure::classify),
        );
    let handle = ResultHandle {
        json: prepared.plan.cli.json,
        feature: prepared.plan.cli.feature(),
        result,
        stop,
        extra: None,
        school_write: requirements.class == CommandClass::SchoolWrite,
    };
    match recovery {
        Some((target, ubaa_core::facade::ReadFailure::SharedStateChanged)) => {
            AttemptOutcome::SharedStateChanged {
                target,
                result: handle,
            }
        }
        Some((target, ubaa_core::facade::ReadFailure::AuthExpired(route))) => {
            AttemptOutcome::AuthExpired {
                target,
                route,
                result: handle,
            }
        }
        None => AttemptOutcome::Completed(handle),
    }
}

/// 显式聚合认证沿自身语义执行，不进入认证过期重跑器。
pub async fn execute_auth_attempt(
    prepared: &PreparedCommand,
    backend: &ubaa_core::facade::UbaaClient,
    control: &CommandControl,
) -> AttemptOutcome {
    let result = Box::pin(
        control.run(crate::command::execute::aggregate::execute_auth(
            prepared.plan.cli.clone(),
            backend,
            &mut Cursor::new(prepared.input.as_slice()),
        )),
    )
    .await;
    extra_outcome(prepared, result.map(|r| ExtraResult::Auth(Box::new(r))))
}
fn extra_outcome(
    prepared: &PreparedCommand,
    result: Result<ExtraResult, StopReason>,
) -> AttemptOutcome {
    let stop = result.as_ref().err().copied();
    let extra = result.ok();
    AttemptOutcome::Completed(ResultHandle {
        json: prepared.plan.cli.json,
        feature: prepared.plan.cli.feature(),
        result: Err(RoutedError {
            error: crate::command::io::input::invalid_input("命令执行未完成"),
            resolution: None,
        }),
        stop,
        extra,
        school_write: false,
    })
}

struct GuardedWriter<'a, W> {
    writer: &'a mut W,
    control: &'a CommandControl,
}
impl<W: Write> Write for GuardedWriter<'_, W> {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.control
            .check()
            .map_err(|_| std::io::Error::other("命令交付已停止"))?;
        self.writer.write(bytes)
    }
    fn flush(&mut self) -> std::io::Result<()> {
        self.control
            .check()
            .map_err(|_| std::io::Error::other("命令交付已停止"))?;
        self.writer.flush()
    }
}

#[cfg(test)]
mod delivery_tests {
    use super::*;
    fn assert_write_stop(control: &CommandControl, expected_exit: i32, expected_code: &str) {
        let prepared = prepare_input(
            crate::command::parse([
                "ubaa-cli",
                "--json",
                "bykc",
                "select",
                "--course-id",
                "42",
                "--confirm-write",
            ])
            .unwrap(),
            &mut Cursor::new([]),
            &CommandControl::default(),
        )
        .unwrap();
        let result = outcome(
            &prepared,
            Ok(Err(RoutedError {
                error: UbaaError::new(
                    ErrorCode::UpstreamUnavailable,
                    ErrorKind::Network,
                    false,
                    "上游暂不可用",
                ),
                resolution: Some(ubaa_core::facade::RouteResolution {
                    mode: ConnectionMode::WebVpn,
                    policy: ubaa_core::facade::RoutePolicy::WebVpn,
                    diagnostic: ubaa_core::facade::RouteDiagnostic {
                        network: ubaa_core::facade::NetworkState::Unknown,
                        initial_route: ConnectionMode::WebVpn,
                        mode: ConnectionMode::WebVpn,
                        used_fallback: false,
                    },
                }),
            })),
        )
        .into_result();
        let (mut out, mut err) = (vec![], vec![]);
        assert_eq!(result.render(control, &mut out, &mut err), expected_exit);
        let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(value["error"]["code"], expected_code);
        assert!(
            value["error"]["message"]
                .as_str()
                .is_some_and(|message| message.contains("禁止自动重试"))
        );
    }
    #[test]
    fn 写操作交付前取消返回停止错误并提示禁止自动重试() {
        let control = CommandControl::default();
        control.cancel();
        assert_write_stop(&control, 7, "internal_error");
    }
    #[test]
    fn 写操作交付前到期返回超时并提示禁止自动重试() {
        assert_write_stop(
            &CommandControl::new(std::time::Instant::now(), std::time::Duration::ZERO),
            5,
            "timeout",
        );
    }
}

#[test]
fn 阳光执行使用准备时照片快照且不重新读取文件() {
    let temp = ubaa_test_support::test_temp_dir("ubaa_cli_command_ygdk_photo").unwrap();
    let directory = temp.path();
    let photo = directory.join("合成照片.JPG");
    std::fs::write(&photo, b"synthetic-photo").unwrap();
    let plan = crate::command::parse([
        "ubaa-cli",
        "--json",
        "ygdk",
        "submit",
        "--classify-id",
        "1",
        "--item-id",
        "2",
        "--start-time",
        "2026-11-05 08:00",
        "--end-time",
        "2026-11-05 09:00",
        "--photo",
        photo.to_str().unwrap(),
        "--confirm-write",
    ])
    .unwrap();
    let control = crate::command::CommandControl::default();
    let prepared = crate::command::prepare_input(plan, &mut Cursor::new([]), &control).unwrap();
    std::fs::remove_file(&photo).unwrap();
    let snapshot = prepared.ygdk_request.unwrap().photo;
    assert_eq!(snapshot.bytes, b"synthetic-photo");
    assert_eq!(snapshot.mime_type, "image/jpeg");
    assert!(!format!("{snapshot:?}").contains("合成照片.JPG"));
}
