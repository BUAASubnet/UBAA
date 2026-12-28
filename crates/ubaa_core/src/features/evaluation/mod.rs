//! SPOC 教学评教的 fresh typed 读取与批量提交边界。
#![allow(clippy::missing_errors_doc)]

mod parser;
mod payload;
pub(crate) mod read;
pub(crate) mod scan;
mod write;

use crate::error::{ErrorCode, UbaaError};

#[cfg(test)]
pub use parser::parse_courses;
pub(crate) use read::get_all;
pub(crate) use write::{preflight_submit_courses, submit_courses, validate_submit_courses_request};

pub(super) const CAS_URL: &str = "https://spoc.buaa.edu.cn/pjxt/cas";
pub(super) const TASKS_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/personnelEvaluation/listObtainPersonnelEvaluationTasks";
pub(super) const QUESTIONNAIRES_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/getQuestionnaireListToTask";
pub(super) const COURSES_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/getRequiredReviewsData";
pub(super) const CONFIRM_PATTERN_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/confirmQuestionnairePattern";
pub(super) const REVISE_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/reviseQuestionnairePattern";
pub(super) const TOPIC_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/getQuestionnaireTopic";
pub(super) const SUBMIT_URL: &str =
    "https://spoc.buaa.edu.cn/pjxt/evaluationMethodSix/submitSaveEvaluation";

#[track_caller]
pub(super) fn upstream_error(message: &'static str) -> UbaaError {
    UbaaError::upstream_changed(message).with_diagnostic("parse", "response_shape_invalid")
}

#[track_caller]
pub(super) fn authority_error() -> UbaaError {
    upstream_error("评教提交资格核对响应无效")
        .with_diagnostic("preflight", "authority_check_failed")
}

#[track_caller]
pub(super) fn invalid_input(message: &'static str) -> UbaaError {
    UbaaError::invalid_input(message)
}

pub(super) fn must_propagate(error: &UbaaError) -> bool {
    error.is_campus_network_required()
        || matches!(
            error.code,
            ErrorCode::AuthenticationRequired
                | ErrorCode::InvalidCredentials
                | ErrorCode::PermissionDenied
                | ErrorCode::UpdateRequired
        )
}

#[cfg(test)]
mod tests;
