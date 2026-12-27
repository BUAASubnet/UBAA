//! 教学评教 handler。

use crate::command::args::{EvaluationArgs, EvaluationCommand};
use crate::command::execute::{routed_readonly, routed_readonly_observed};
use crate::command::io::input::invalid_input;
use crate::command::io::schema::{CliFeature, CommandOutput};
use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::{Routed, RoutedError, RoutedResult, pending_targets_from_response};

const CONFIRM_WRITE_MESSAGE: &str = "评教是写操作，必须显式指定 --confirm-write";
pub(in crate::command::execute) async fn run_routed_evaluation(
    arguments: EvaluationArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        EvaluationCommand::All => {
            routed_readonly(client.scan_evaluation().await, CliFeature::Evaluation)
        }
        EvaluationCommand::Pending => routed_readonly_observed(
            client
                .scan_evaluation()
                .await
                .map(|Routed { data, resolution }| Routed {
                    data: (
                        data.courses
                            .into_iter()
                            .filter(|course| !course.is_evaluated)
                            .collect::<Vec<_>>(),
                        (!data.failed_scopes.is_empty()).then_some(data.failed_scopes),
                    ),
                    resolution,
                }),
            CliFeature::Evaluation,
        ),
        EvaluationCommand::SubmitPending { confirm_write } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input(CONFIRM_WRITE_MESSAGE),
                    resolution: None,
                });
            }
            let authority = client.scan_evaluation().await?;
            let request =
                pending_targets_from_response(&authority.data).map_err(|error| RoutedError {
                    error,
                    resolution: Some(authority.resolution),
                })?;
            let batch = client
                .evaluation_submit_courses_if_route_matches(request, authority.resolution.mode)
                .await?;
            let route = batch.resolution.mode;
            Ok(Routed {
                data: CommandOutput::EvaluationBatch {
                    data: batch.data,
                    route,
                },
                resolution: batch.resolution,
            })
        }
    }
}
