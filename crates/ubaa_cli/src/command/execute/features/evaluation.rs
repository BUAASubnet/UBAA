//! 教学评教 handler。

use std::collections::HashSet;

use ubaa_core::facade::{
    ActionEligibility, EvaluationCoursesResponse, EvaluationSubmitCoursesRequest,
    EvaluationSubmitTarget, Result, Routed, RoutedError, RoutedResult,
};

use crate::command::args::{EvaluationArgs, EvaluationCommand};
use crate::command::backend::RoutedCliBackend;
use crate::command::execute::{routed_readonly, routed_readonly_observed};
use crate::command::io::input::{invalid_input, upstream_changed};
use crate::command::io::schema::{CliFeature, CommandOutput};

const CONFIRM_WRITE_MESSAGE: &str = "评教是写操作，必须显式指定 --confirm-write";
const NO_PENDING_MESSAGE: &str = "没有可提交的待评课程";
const UNSAFE_PENDING_MESSAGE: &str = "待评课程资格或提交目标无法安全确认，请刷新后重试";

pub(in crate::command::execute) async fn run_routed_evaluation<B: RoutedCliBackend + Send>(
    arguments: EvaluationArgs,
    backend: &mut B,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        EvaluationCommand::All => {
            routed_readonly(backend.evaluation_all().await, CliFeature::Evaluation)
        }
        EvaluationCommand::Pending => routed_readonly_observed(
            backend
                .evaluation_all()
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
            let authority = backend.evaluation_all().await?;
            let request = pending_request(authority.data).map_err(|error| RoutedError {
                error,
                resolution: Some(authority.resolution),
            })?;
            let batch = backend.evaluation_submit_courses(request).await?;
            let route = batch.resolution.mode;
            Ok(Routed {
                data: CommandOutput::EvaluationBatch {
                    data: batch.data.into(),
                    route,
                },
                resolution: batch.resolution,
            })
        }
    }
}

fn pending_request(response: EvaluationCoursesResponse) -> Result<EvaluationSubmitCoursesRequest> {
    if !response.failed_scopes.is_empty() {
        return Err(upstream_changed(UNSAFE_PENDING_MESSAGE));
    }
    let mut targets = Vec::new();
    let mut unique = HashSet::new();
    for course in response
        .courses
        .into_iter()
        .filter(|course| !course.is_evaluated)
    {
        if course.submit_eligibility != ActionEligibility::Allowed {
            return Err(upstream_changed(UNSAFE_PENDING_MESSAGE));
        }
        let target = course
            .submit_target
            .and_then(normalize_target)
            .ok_or_else(|| upstream_changed(UNSAFE_PENDING_MESSAGE))?;
        if !unique.insert(target.clone()) {
            return Err(upstream_changed(UNSAFE_PENDING_MESSAGE));
        }
        targets.push(target);
    }
    if targets.is_empty() {
        return Err(invalid_input(NO_PENDING_MESSAGE));
    }
    Ok(EvaluationSubmitCoursesRequest { targets })
}

fn normalize_target(target: EvaluationSubmitTarget) -> Option<EvaluationSubmitTarget> {
    let rwid = canonical_required(target.rwid)?;
    let wjid = canonical_required(target.wjid)?;
    let kcdm = canonical_required(target.kcdm)?;
    let bpdm = match target.bpdm {
        None => None,
        Some(value) if value.is_empty() => None,
        Some(value) if value == value.trim() => Some(value),
        Some(_) => return None,
    };
    Some(EvaluationSubmitTarget {
        rwid,
        wjid,
        kcdm,
        bpdm,
    })
}

fn canonical_required(value: String) -> Option<String> {
    (!value.is_empty() && value == value.trim()).then_some(value)
}
