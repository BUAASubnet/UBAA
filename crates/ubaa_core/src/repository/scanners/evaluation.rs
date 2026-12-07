//! 教学评教自驱扫描器。

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheScope,
    CachedEvaluationCourses, ReadFence,
};
use crate::domain::EvaluationCoursesResponse;
use crate::error::Result;
use crate::features::evaluation::read as eval_read;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::BatchEmitter;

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
    let had_local_cache = repo.read_cache(&scope, now_secs).ok().flatten().is_some();
    let mut emitter = BatchEmitter::new(repo.events(), "evaluation", had_local_cache);

    let fallback_username = auth.known_username();
    let response = eval_read::get_all_strict(runtime, fallback_username.as_deref()).await?;
    let cached = CachedEvaluationCourses::from(response.clone());
    let _ = repo.publish_or_commit(
        fence,
        &scope,
        CachePayload::EvaluationCurrent(cached),
        CacheObservation {
            source_at: now_secs,
            attempted_at: now_secs,
        },
        CacheCompleteness::Complete,
        Vec::new(),
    );
    let mutation_seq = repo.current_mutation_seq().unwrap_or(0);
    emitter.finish(mutation_seq);
    Ok(response)
}
