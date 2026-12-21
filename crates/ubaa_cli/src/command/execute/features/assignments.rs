//! SPOC、希冀与课堂签到 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::JudgeAssignmentKey;
use ubaa_core::facade::Result;
use ubaa_core::facade::{RoutedError, RoutedResult};

use crate::command::args::{
    JudgeArgs, JudgeAssignmentCommand, JudgeCommand, SigninArgs, SigninCommand, SpocArgs,
    SpocAssignmentCommand, SpocCommand,
};
use crate::command::backend::RoutedCliBackend;
use crate::command::execute::{routed_readonly, routed_readonly_observed};
use crate::command::io::input::invalid_input;
use crate::command::io::schema::CommandOutput;

pub(in crate::command::execute) async fn run_routed_spoc<B: RoutedCliBackend + Send>(
    arguments: SpocArgs,
    backend: &mut B,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        SpocCommand::Assignments => {
            routed_readonly(backend.spoc_assignments().await, CliFeature::Spoc)
        }
        SpocCommand::Diagnostics => routed_readonly(
            backend.spoc_assignments_diagnostics().await,
            CliFeature::Spoc,
        ),
        SpocCommand::Assignment {
            command: SpocAssignmentCommand::Show { id },
        } => routed_readonly(backend.spoc_assignment(&id).await, CliFeature::Spoc),
    }
}

pub(in crate::command::execute) async fn run_routed_judge<B: RoutedCliBackend + Send>(
    arguments: JudgeArgs,
    backend: &mut B,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        JudgeCommand::Assignments { include_expired } => routed_readonly_observed(
            backend.judge_assignments_observed(include_expired).await,
            CliFeature::Judge,
        ),
        JudgeCommand::Diagnostics { include_expired } => routed_readonly(
            backend.judge_assignments_diagnostics(include_expired).await,
            CliFeature::Judge,
        ),
        JudgeCommand::Assignment {
            command: JudgeAssignmentCommand::Show { course_id, id },
        } => routed_readonly(
            backend.judge_assignment(&course_id, &id).await,
            CliFeature::Judge,
        ),
        JudgeCommand::Assignment {
            command: JudgeAssignmentCommand::Details { keys },
        } => {
            let parsed = keys
                .into_iter()
                .map(|key| {
                    let (course_id, assignment_id) = key.split_once(':').ok_or_else(|| {
                        invalid_input("希冀详情键必须使用 course-id:assignment-id 格式")
                    })?;
                    if course_id.is_empty() || assignment_id.is_empty() {
                        return Err(invalid_input(
                            "希冀详情键必须使用 course-id:assignment-id 格式",
                        ));
                    }
                    Ok(JudgeAssignmentKey {
                        course_id: course_id.into(),
                        assignment_id: assignment_id.into(),
                    })
                })
                .collect::<Result<Vec<_>>>()
                .map_err(|error| RoutedError {
                    error,
                    resolution: None,
                })?;
            routed_readonly(
                backend.judge_assignment_details(&parsed).await,
                CliFeature::Judge,
            )
        }
    }
}

pub(in crate::command::execute) async fn run_routed_signin<B: RoutedCliBackend + Send>(
    arguments: SigninArgs,
    backend: &mut B,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        SigninCommand::Today => routed_readonly(backend.signin_today().await, CliFeature::Signin),
        SigninCommand::Perform {
            course_id,
            confirm_write,
        } => {
            let result = match normalize_signin_course_id(&course_id) {
                Ok(course_id) if confirm_write => backend.signin_perform(course_id).await,
                Ok(_) => Err(RoutedError {
                    error: invalid_input("签到是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                }),
                Err(error) => Err(RoutedError {
                    error,
                    resolution: None,
                }),
            };
            routed_readonly(result, CliFeature::Signin)
        }
    }
}

fn normalize_signin_course_id(course_id: &str) -> Result<&str> {
    let normalized = course_id.trim();
    if normalized.is_empty() {
        Err(invalid_input("课程编号不能为空"))
    } else {
        Ok(normalized)
    }
}
