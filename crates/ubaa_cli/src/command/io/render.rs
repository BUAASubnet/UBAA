//! CLI 结果、路线错误与启动错误渲染。

use std::io::Write;

use serde_json::Value;
use ubaa_core::facade::ConnectionMode;
use ubaa_core::facade::UbaaError;
use ubaa_core::facade::{RouteResolution, Routed, RoutedError, RoutedResult};

use crate::command::io::error::CliJsonError;
use crate::command::io::exit_code::{ExitCode, exit_code};
use crate::command::io::human::render_human;
use crate::command::io::input::write_json;
use crate::command::io::schema::{
    CliEvaluationBatchResult, CliEvaluationCourseOutcome, CliFeature, CommandOutput,
    ResolvedRoutedJsonMeta, RoutedJsonEnvelope, UnresolvedRoutedJsonMeta, command_output_value,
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
                let value = match command_output_value(data) {
                    Ok(value) => value,
                    Err(error) => {
                        return render_resolved_error(
                            true, feature, resolution, error, stdout, stderr,
                        );
                    }
                };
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

fn evaluation_unknown_message(data: &CliEvaluationBatchResult) -> Option<&str> {
    data.items
        .iter()
        .find(|item| item.outcome == CliEvaluationCourseOutcome::OutcomeUnknown)
        .map(|item| item.message.as_str())
}

fn render_incomplete_evaluation_batch<O: Write, E: Write>(
    json_mode: bool,
    data: CliEvaluationBatchResult,
    route: ConnectionMode,
    resolution: RouteResolution,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let Some(error) = evaluation_unknown_message(&data)
        .map(UbaaError::outcome_unknown)
        .or_else(|| data.interruption.clone())
    else {
        return ExitCode::Internal as i32;
    };
    let code = exit_code(error.code) as i32;
    if json_mode {
        let Ok(data) = serde_json::to_value(data) else {
            return ExitCode::Internal as i32;
        };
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
    data: &Value,
    feature: CliFeature,
    route: ConnectionMode,
) -> std::io::Result<()> {
    if feature == CliFeature::Finance {
        return super::finance::write(stdout, route, data);
    }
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
