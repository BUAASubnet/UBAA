//! 根据门户明确身份选择学业系统。
mod gsmis;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::runtime::ClientRuntime;
pub(crate) use gsmis::{exam_terms, exams, grades, is_term, require_term};

pub(crate) use crate::internal::route_state::StudentKind;

pub(super) fn parse_student_kind(identity: &str) -> Option<StudentKind> {
    match identity.trim() {
        "本科生" => Some(StudentKind::Undergraduate),
        "研究生" | "硕士研究生" | "博士研究生" => Some(StudentKind::Graduate),
        _ => None,
    }
}

pub(crate) async fn identity(runtime: &mut ClientRuntime) -> Result<StudentKind> {
    crate::features::require_session(runtime)?;
    runtime.ensure_session_revision()?;
    let owner = runtime.feature_state();
    let _guard = owner.academic_identity_read.lock().await;
    if let Some(kind) = owner.cached_academic_identity() {
        return Ok(kind);
    }
    let profile = crate::features::campus::get_profile(runtime).await?;
    let kind = parse_student_kind(&profile.identity).ok_or_else(|| {
        UbaaError::new(
            ErrorCode::Unsupported,
            ErrorKind::Upstream,
            false,
            "门户身份暂不支持学业查询",
        )
    })?;
    runtime.ensure_session_revision()?;
    Ok(kind)
}

#[cfg(all(test, feature = "test-contract"))]
mod tests;
