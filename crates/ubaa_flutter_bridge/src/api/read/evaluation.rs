use crate::api::mirrors::{ActionEligibility, EvaluationCoursesResponse, EvaluationSubmitTarget};
use std::collections::HashMap;

pub(super) fn sanitize_evaluation(
    mut response: EvaluationCoursesResponse,
) -> EvaluationCoursesResponse {
    let mut target_counts = HashMap::new();
    for target in response
        .courses
        .iter()
        .filter_map(|course| course.submit_target.clone())
        .filter_map(normalize_evaluation_target_identity)
    {
        *target_counts.entry(target).or_insert(0_u32) += 1;
    }
    for course in &mut response.courses {
        course.submit_target = course.submit_target.take().and_then(canonical_target);
        let consistent = course.submit_target.as_ref().is_some_and(|target| {
            !course.is_evaluated
                && !course.kcmc.trim().is_empty()
                && !course.bpmc.trim().is_empty()
                && course.id == evaluation_course_id(target)
                && target_counts.get(target) == Some(&1)
        });
        match course.submit_eligibility {
            ActionEligibility::Allowed if consistent => {}
            ActionEligibility::Denied | ActionEligibility::Unknown
                if course.submit_target.is_none() => {}
            _ => {
                course.submit_eligibility = ActionEligibility::Unknown;
                course.submit_target = None;
            }
        }
    }
    response
}

fn evaluation_course_id(target: &EvaluationSubmitTarget) -> String {
    format!(
        "{}_{}_{}_{}",
        target.rwid,
        target.wjid,
        target.kcdm,
        target.bpdm.as_deref().unwrap_or_default(),
    )
}

fn canonical_target(target: EvaluationSubmitTarget) -> Option<EvaluationSubmitTarget> {
    let required = [&target.rwid, &target.wjid, &target.kcdm];
    if required
        .into_iter()
        .any(|value| value.is_empty() || value.trim() != value)
    {
        return None;
    }
    let bpdm = match target.bpdm {
        None => None,
        Some(value) if value.is_empty() => None,
        Some(value) if value.trim() == value => Some(value),
        Some(_) => return None,
    };
    Some(EvaluationSubmitTarget {
        rwid: target.rwid,
        wjid: target.wjid,
        kcdm: target.kcdm,
        bpdm,
    })
}

fn normalize_evaluation_target_identity(
    target: EvaluationSubmitTarget,
) -> Option<EvaluationSubmitTarget> {
    let rwid = target.rwid.trim().to_owned();
    let wjid = target.wjid.trim().to_owned();
    let kcdm = target.kcdm.trim().to_owned();
    if rwid.is_empty() || wjid.is_empty() || kcdm.is_empty() {
        return None;
    }
    let bpdm = target
        .bpdm
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty());
    Some(EvaluationSubmitTarget {
        rwid,
        wjid,
        kcdm,
        bpdm,
    })
}
