//! 教学评教自驱扫描器。

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CachePayload, CacheQuery, CacheScope, CacheWriteMode, CachedEvaluationCourses, ReadFence,
};
use crate::domain::EvaluationCoursesResponse;
use crate::error::Result;
use crate::features::evaluation::scan::Cursor;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::session::ScanSession;

pub(crate) async fn run_evaluation_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    now_secs: i64,
) -> Result<EvaluationCoursesResponse> {
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Evaluation).lock().await;

    let scope = CacheScope {
        route: runtime.mode(),
        query: CacheQuery::EvaluationCurrent,
    };
    let session = ScanSession::new(repo, fence, scope, "evaluation", now_secs);

    let fallback_username = auth.known_username();
    let mut cursor = Cursor::default();
    while !cursor.finished {
        cursor
            .advance(runtime, fallback_username.as_deref())
            .await?;
    }
    let response = cursor.data();
    let mode = if cursor.complete() {
        CacheWriteMode::ReplaceComplete
    } else {
        CacheWriteMode::PreservePreviousIfIncomplete
    };
    session.commit_final(
        CachePayload::EvaluationCurrent(CachedEvaluationCourses::from(response.clone())),
        mode,
    );
    Ok(response)
}
