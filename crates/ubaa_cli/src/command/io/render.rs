//! CLI 结果、路线错误与启动错误渲染。

use std::io::Write;
use ubaa_core::facade::{EvaluationBatchResult, EvaluationCourseOutcome};

use serde_json::Value;
use ubaa_core::facade::ConnectionMode;
use ubaa_core::facade::UbaaError;
use ubaa_core::facade::{RouteResolution, Routed, RoutedError, RoutedResult};

use crate::command::io::error::CliJsonError;
use crate::command::io::exit_code::{ExitCode, exit_code};
use crate::command::io::human::render_human;
use crate::command::io::input::write_json;
use crate::command::io::schema::{
    CliFeature, CommandOutput, ResolvedRoutedJsonMeta, RoutedJsonEnvelope, UnresolvedRoutedJsonMeta,
};

pub(crate) fn render_routed_result<O: Write, E: Write>(
    json_mode: bool,
    feature: CliFeature,
    result: RoutedResult<CommandOutput>,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    match result {
        Ok(Routed {
            data: CommandOutput::EvaluationBatch { data, route },
            resolution,
        }) if data.interruption.is_some() || evaluation_unknown_message(&data).is_some() => {
            render_incomplete_evaluation_batch(json_mode, data, route, resolution, stdout, stderr)
        }
        Ok(Routed { data, resolution }) => {
            if let CommandOutput::Readonly {
                incomplete: Some(scopes),
                ..
            } = &data
            {
                let _ = writeln!(
                    stderr,
                    "部分读取失败（{}）：{}",
                    feature.as_str(),
                    scopes.join("、")
                );
            }
            if json_mode {
                let value = super::routed_data::CliRoutedData::from(data);
                let meta = ResolvedRoutedJsonMeta::from_resolution(feature, resolution);
                if write_json(stdout, &RoutedJsonEnvelope::success(value, meta)).is_err() {
                    return ExitCode::Internal as i32;
                }
            } else {
                match data {
                    CommandOutput::Readonly {
                        data,
                        route,
                        feature,
                        ..
                    } => {
                        if write_readonly(stdout, &data, feature, route).is_err() {
                            return ExitCode::Internal as i32;
                        }
                    }
                    output => {
                        if render_human(output, stdout).is_err() {
                            return ExitCode::Internal as i32;
                        }
                    }
                }
            }
            ExitCode::Success as i32
        }
        Err(RoutedError {
            error,
            resolution: Some(resolution),
        }) => render_resolved_error(json_mode, feature, resolution, error, stdout, stderr),
        Err(RoutedError {
            error,
            resolution: None,
        }) => render_startup_error(json_mode, feature, error, stdout, stderr),
    }
}

fn evaluation_unknown_message(data: &EvaluationBatchResult) -> Option<&str> {
    data.items
        .iter()
        .find(|item| item.outcome == EvaluationCourseOutcome::OutcomeUnknown)
        .map(|item| item.message.as_str())
}

fn render_incomplete_evaluation_batch<O: Write, E: Write>(
    json_mode: bool,
    mut data: EvaluationBatchResult,
    route: ConnectionMode,
    resolution: RouteResolution,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let Some(error) = evaluation_unknown_message(&data)
        .map(UbaaError::outcome_unknown)
        .or(data.interruption.take())
    else {
        return ExitCode::Internal as i32;
    };
    let code = exit_code(error.code) as i32;
    if json_mode {
        let meta = ResolvedRoutedJsonMeta::from_resolution(CliFeature::Evaluation, resolution);
        let envelope = RoutedJsonEnvelope::evaluation_incomplete_batch(
            data,
            CliJsonError::from_core(error),
            meta,
        );
        if write_json(stdout, &envelope).is_err() {
            return ExitCode::Internal as i32;
        }
    } else {
        if render_human(CommandOutput::EvaluationBatch { data, route }, stdout).is_err() {
            return ExitCode::Internal as i32;
        }
        if writeln!(stderr, "错误：{error}").is_err() {
            return ExitCode::Internal as i32;
        }
    }
    code
}

fn render_resolved_error<O: Write, E: Write>(
    json_mode: bool,
    feature: CliFeature,
    resolution: RouteResolution,
    error: UbaaError,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let exit_code = exit_code(error.code) as i32;
    if json_mode {
        let error = CliJsonError::from_core(error);
        let meta = ResolvedRoutedJsonMeta::from_resolution(feature, resolution);
        let envelope = RoutedJsonEnvelope::<Value>::resolved_failure(error, meta);
        if write_json(stdout, &envelope).is_err() {
            return ExitCode::Internal as i32;
        }
    } else if writeln!(stderr, "错误：{error}").is_err() {
        return ExitCode::Internal as i32;
    }
    exit_code
}

/// 在后端构造前展示错误，并保持 JSON 标准输出约束。
fn render_startup_error_unflushed<O: Write, E: Write>(
    json_mode: bool,
    feature: CliFeature,
    error: UbaaError,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let exit_code = exit_code(error.code) as i32;
    if json_mode {
        let envelope = RoutedJsonEnvelope::<Value>::unresolved_failure(
            CliJsonError::from_core(error),
            UnresolvedRoutedJsonMeta::new(feature),
        );
        if write_json(stdout, &envelope).is_err() {
            return ExitCode::Internal as i32;
        }
    } else if writeln!(stderr, "错误：{error}").is_err() {
        return ExitCode::Internal as i32;
    }
    exit_code
}

fn write_readonly<W: Write>(
    stdout: &mut W,
    data: &super::routed_data::CliRoutedData,
    feature: CliFeature,
    route: ConnectionMode,
) -> std::io::Result<()> {
    use super::routed_data::CliRoutedData;
    match data {
        CliRoutedData::FinanceIncomes(incomes) => {
            return super::finance::write_incomes(stdout, incomes);
        }
        CliRoutedData::FinancePrivateReimbursements(records) => {
            return super::finance::write_reimbursements(stdout, records);
        }
        CliRoutedData::DormitoryInfo(info) => {
            return super::campus::write_dormitory_info(stdout, info);
        }
        CliRoutedData::ElectricityMeters(meters) => {
            return super::campus::write_dormitory_meters(stdout, meters);
        }
        _ => {}
    }
    let data = &serde_json::to_value(data)?;
    if !super::campus::write(stdout, feature, route, data)? {
        writeln!(stdout, "{} ({route:?}): {data}", feature.as_str())?;
    }
    Ok(())
}

/// 在构造后端之前交付既有启动错误并刷新两条流。
pub fn render_startup_error<O: Write, E: Write>(
    json_mode: bool,
    feature: CliFeature,
    error: UbaaError,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let code = render_startup_error_unflushed(json_mode, feature, error, stdout, stderr);
    crate::command::runtime::finish_output(code, stdout, stderr)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::command::io::routed_data::CliRoutedData;
    use ubaa_core::facade::{
        JudgeAssignmentsDiagnostics, NetworkState, RouteDiagnostic, RoutePolicy, SpocAssignments,
        SpocAssignmentsDiagnostics,
    };

    #[test]
    fn 财务空列表按命令区分且不显示路线() {
        use ubaa_core::facade::{FinanceIncomes, FinancePrivateReimbursements};
        for (data, expected) in [
            (
                CliRoutedData::from(FinanceIncomes {
                    entries: vec![],
                    total: 0,
                }),
                "收入记录：0 笔",
            ),
            (
                CliRoutedData::from(FinancePrivateReimbursements {
                    entries: vec![],
                    total: 0,
                }),
                "报销记录：0 笔",
            ),
        ] {
            let mut out = Vec::new();
            write_readonly(&mut out, &data, CliFeature::Finance, ConnectionMode::Direct).unwrap();
            assert_eq!(String::from_utf8(out).unwrap().trim(), expected);
        }
    }

    #[test]
    fn 诊断输出仅公开统计和业务结果且部分失败单独提示() {
        let route = ConnectionMode::Direct;
        let spoc = SpocAssignmentsDiagnostics {
            global_page_count: 2,
            complete: true,
            result: SpocAssignments {
                term_code: "2025-2026-2".into(),
                term_name: None,
                assignments: vec![],
            },
        };
        let judge = JudgeAssignmentsDiagnostics {
            course_count: 3,
            raw_anchor_count: 7,
            filtered_unique_count: 2,
            summaries: vec![],
        };
        for (feature, data, incomplete) in [
            (CliFeature::Spoc, CliRoutedData::from(spoc), None),
            (
                CliFeature::Judge,
                CliRoutedData::from(judge),
                Some(vec!["未读课程".into()]),
            ),
        ] {
            let result = Routed {
                resolution: RouteResolution {
                    mode: route,
                    policy: RoutePolicy::Direct,
                    diagnostic: RouteDiagnostic::new(NetworkState::Campus, route),
                },
                data: CommandOutput::Readonly {
                    feature,
                    data: Box::new(data),
                    route,
                    incomplete,
                },
            };
            let (mut stdout, mut stderr) = (Vec::new(), Vec::new());
            assert_eq!(
                render_routed_result(true, feature, Ok(result), &mut stdout, &mut stderr),
                0
            );
            let output: Value = serde_json::from_slice(&stdout).unwrap();
            assert_eq!(output["meta"]["resolvedRoute"], "direct");
            if feature == CliFeature::Spoc {
                assert_eq!(
                    output["data"],
                    serde_json::json!({"globalPageCount":2,"result":{"termCode":"2025-2026-2","termName":null,"assignments":[]}})
                );
                assert_eq!(stderr.len(), 0);
            } else {
                assert_eq!(
                    output["data"],
                    serde_json::json!({"courseCount":3,"rawAnchorCount":7,"filteredUniqueCount":2,"summaries":[]})
                );
                assert!(String::from_utf8(stderr).unwrap().contains("未读课程"));
            }
        }
    }
}
