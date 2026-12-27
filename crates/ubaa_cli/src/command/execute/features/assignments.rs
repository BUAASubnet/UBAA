//! SPOC、希冀与课堂签到 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::JudgeAssignmentKey;
use ubaa_core::facade::Result;
use ubaa_core::facade::{RoutedError, RoutedResult};

use crate::command::args::{
    JudgeArgs, JudgeAssignmentCommand, JudgeCommand, SigninArgs, SigninCommand, SpocArgs,
    SpocAssignmentCommand, SpocCommand,
};
use crate::command::execute::{routed_readonly, routed_readonly_observed};
use crate::command::io::input::invalid_input;
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::UbaaClient;

pub(in crate::command::execute) async fn run_routed_spoc(
    arguments: SpocArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        SpocCommand::Assignments => routed_readonly(client.scan_spoc(None).await, CliFeature::Spoc),
        SpocCommand::Diagnostics => routed_readonly(
            client.spoc_assignments_diagnostics().await,
            CliFeature::Spoc,
        ),
        SpocCommand::Assignment {
            command: SpocAssignmentCommand::Show { id },
        } => routed_readonly(client.spoc_assignment(&id).await, CliFeature::Spoc),
    }
}

pub(in crate::command::execute) async fn run_routed_judge(
    arguments: JudgeArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        JudgeCommand::Assignments { include_expired } => routed_readonly_observed(
            client
                .scan_judge(include_expired, false)
                .await
                .map(|routed| ubaa_core::facade::Routed {
                    data: (
                        routed.data.summaries,
                        (routed.data.completeness
                            != ubaa_core::facade::CacheCompleteness::Complete)
                            .then(|| {
                                routed
                                    .data
                                    .failed_subscopes
                                    .into_iter()
                                    .map(|failure| failure.scope)
                                    .collect()
                            }),
                    ),
                    resolution: routed.resolution,
                }),
            CliFeature::Judge,
        ),
        JudgeCommand::Diagnostics { include_expired } => routed_readonly(
            client.judge_assignments_diagnostics(include_expired).await,
            CliFeature::Judge,
        ),
        JudgeCommand::Assignment {
            command: JudgeAssignmentCommand::Show { course_id, id },
        } => routed_readonly(
            client.judge_assignment(&course_id, &id).await,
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
                client.judge_assignment_details(&parsed).await,
                CliFeature::Judge,
            )
        }
    }
}

pub(in crate::command::execute) async fn run_routed_signin(
    arguments: SigninArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        SigninCommand::Today => routed_readonly(client.signin_today().await, CliFeature::Signin),
        SigninCommand::Perform {
            course_id,
            confirm_write,
        } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("签到是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            let result = client.signin_perform(&course_id).await;
            routed_readonly(result, CliFeature::Signin)
        }
    }
}
