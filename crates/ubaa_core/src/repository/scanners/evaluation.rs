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

use super::session::{ScanFence, ScanSession};

pub(crate) async fn run_evaluation_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    now_secs: i64,
) -> Result<EvaluationCoursesResponse> {
    let route_fence = ScanFence::new(runtime, fence);
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Evaluation).lock().await;

    let scope = CacheScope {
        route: runtime.mode(),
        query: CacheQuery::EvaluationCurrent,
    };
    let session = ScanSession::new(repo, &route_fence, scope, "evaluation", now_secs);

    let response = Cursor::read(runtime).await?;
    let mode = if response.failed_scopes.is_empty() {
        CacheWriteMode::ReplaceComplete
    } else {
        CacheWriteMode::MergeSubscopes(
            response
                .failed_scopes
                .iter()
                .map(|scope| crate::cache::SubscopeFailure {
                    scope: scope.clone(),
                    code: String::new(),
                    message: String::new(),
                })
                .collect(),
        )
    };
    session.commit_final(
        CachePayload::EvaluationCurrent(CachedEvaluationCourses::from(response.clone())),
        mode,
    )?;
    Ok(response)
}
