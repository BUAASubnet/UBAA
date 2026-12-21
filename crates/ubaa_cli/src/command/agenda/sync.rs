//! 同步输出保留操作状态和待同步数量，未验证及未知结果不输出成功。
use super::format::LocalFailure;
use crate::command::CliJsonError;
use crate::command::{CLI_JSON_SCHEMA_VERSION, CommandControl, StopReason};
use schemars::JsonSchema;
use serde::Serialize;

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct AgendaSyncJsonEnvelope {
    schema_version: u32,
    ok: bool,
    data: Option<AgendaSyncData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<SyncFailure>,
    meta: SyncMeta,
}
#[derive(Serialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SyncMeta {
    feature: &'static str,
    operation: &'static str,
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct AgendaSyncData {
    status: &'static str,
    pending_count: usize,
    changed_count: usize,
}
#[derive(Serialize, JsonSchema)]
#[serde(untagged)]
enum SyncFailure {
    Local(LocalFailure<&'static str>),
    Remote(CliJsonError),
}

use std::io::Write;
use ubaa_core::facade::{
    AgendaSyncError, AgendaSyncReport, AgendaSyncStatus, CacheError, ErrorCode, ErrorKind,
    UbaaError,
};

pub struct AgendaSyncCommandResult(pub Result<AgendaSyncReport, AgendaSyncError>);
impl AgendaSyncCommandResult {
    pub fn render(
        self,
        json_mode: bool,
        control: &CommandControl,
        stdout: &mut impl Write,
        stderr: &mut impl Write,
    ) -> i32 {
        let mut result = self.0;
        // 宿主确认总期限后也会发出取消通知。超时时仍需提示只读核对。
        let keep_result = match &result {
            Err(AgendaSyncError::Remote(error)) => error.code == ErrorCode::Timeout,
            Ok(_) => true,
            Err(AgendaSyncError::Local(_)) => false,
        };
        if !keep_result && let Err(reason) = control.check() {
            result = Err(AgendaSyncError::Remote(UbaaError::new(
                if reason == StopReason::Deadline {
                    ErrorCode::Timeout
                } else {
                    ErrorCode::InternalError
                },
                ErrorKind::Internal,
                false,
                reason.message(),
            )));
        }
        let (exit, data, error) = match result {
            Ok(report) => {
                let (exit, code, message) = outcome(report.status);
                let data = AgendaSyncData {
                    status: status(report.status),
                    pending_count: report.pending_count,
                    changed_count: report.changed_count,
                };
                (
                    exit,
                    Some(data),
                    (exit != 0).then(|| SyncFailure::Local(LocalFailure::new(code, message))),
                )
            }
            Err(AgendaSyncError::Remote(error)) => (
                crate::command::io::exit_code::exit_code(error.code) as i32,
                None,
                Some(SyncFailure::Remote(error.into())),
            ),
            Err(AgendaSyncError::Local(error)) => {
                let (code, exit) = match error {
                    CacheError::Inactive => ("registration_required", 3),
                    CacheError::Superseded => ("stale_identity", 3),
                    CacheError::InvalidInput => ("invalid_input", 2),
                    CacheError::Corrupt | CacheError::UnsupportedVersion => ("agenda_corrupt", 7),
                    _ => ("storage", 7),
                };
                (
                    exit,
                    None,
                    Some(SyncFailure::Local(LocalFailure::new(
                        code,
                        "本机日程同步未完成，原数据已保留",
                    ))),
                )
            }
        };
        if json_mode {
            let envelope = AgendaSyncJsonEnvelope {
                schema_version: CLI_JSON_SCHEMA_VERSION,
                ok: exit == 0,
                data,
                error,
                meta: SyncMeta {
                    feature: "agenda",
                    operation: "sync",
                },
            };
            if crate::command::io::input::write_json(stdout, &envelope).is_err() {
                return 7;
            }
        } else if let Some(error) = error {
            let message = match &error {
                SyncFailure::Local(error) => error.message,
                SyncFailure::Remote(error) => &error.message,
            };
            if writeln!(stderr, "错误：{message}").is_err() {
                return 7;
            }
            if let Some(data) = data
                && writeln!(stdout, "本机待同步记录：{}", data.pending_count).is_err()
            {
                return 7;
            }
        } else if let Some(data) = data
            && writeln!(
                stdout,
                "日程同步状态：{}；待同步记录：{}",
                data.status, data.pending_count
            )
            .is_err()
        {
            return 7;
        }
        crate::command::runtime::finish_output(exit, stdout, stderr)
    }
}
fn status(value: AgendaSyncStatus) -> &'static str {
    match value {
        AgendaSyncStatus::UpToDate => "up_to_date",
        AgendaSyncStatus::Pending => "pending",
        AgendaSyncStatus::NeedsCreation => "needs_creation",
        AgendaSyncStatus::LocationUnknown => "location_unknown",
        AgendaSyncStatus::Unverified => "unverified",
        AgendaSyncStatus::OutcomeUnknown => "outcome_unknown",
        AgendaSyncStatus::Failed => "failed",
        AgendaSyncStatus::Conflict => "conflict",
    }
}

fn outcome(value: AgendaSyncStatus) -> (i32, &'static str, &'static str) {
    match value {
        AgendaSyncStatus::UpToDate | AgendaSyncStatus::Pending => (0, "", ""),
        AgendaSyncStatus::NeedsCreation => {
            (2, "sync_needs_creation", "尚未创建云端日程，修改保存在本机")
        }
        AgendaSyncStatus::LocationUnknown => (
            2,
            "sync_location_unknown",
            "尚未找到可确认的云端日程，修改保存在本机",
        ),
        AgendaSyncStatus::OutcomeUnknown => {
            (5, "outcome_unknown", "云端提交结果未知，请先同步核对")
        }
        AgendaSyncStatus::Unverified => {
            (6, "sync_unverified", "云端同步能力尚未验证，修改保存在本机")
        }
        AgendaSyncStatus::Failed => (5, "sync_failed", "同步未完成，修改保存在本机"),
        AgendaSyncStatus::Conflict => (6, "sync_conflict", "云端日程已更新，请重新合并"),
    }
}
