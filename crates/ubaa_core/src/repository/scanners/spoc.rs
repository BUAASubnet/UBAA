//! SPOC 自驱扫描器：扫描分页、去重 `assignment_id`（不因重复标为 `Incomplete`）并节流推送。

use std::collections::HashSet;
use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheScope, ReadFence,
};
use crate::domain::SpocAssignments;
use crate::error::Result;
use crate::features::spoc::scan as spoc_scan;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::BatchEmitter;

#[derive(Clone, Debug)]
pub(crate) struct SpocScanOutcome {
    pub(crate) data: SpocAssignments,
}

pub(crate) async fn run_spoc_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    term_override: Option<&str>,
    now_secs: i64,
) -> Result<SpocScanOutcome> {
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Spoc).lock().await;

    let route = runtime.mode();
    let sel_scope = CacheScope {
        route,
        query: CacheQuery::SpocSelection,
    };
    let had_local_cache = repo
        .read_cache(&sel_scope, now_secs)
        .ok()
        .flatten()
        .is_some();
    let mut emitter = BatchEmitter::new(repo.events(), "spoc", had_local_cache);

    let (term_code, term_name, initial_assignments) = if let Some(explicit) = term_override {
        (
            explicit.to_owned(),
            None,
            SpocAssignments {
                term_code: explicit.to_owned(),
                term_name: None,
                assignments: Vec::new(),
            },
        )
    } else {
        let initial = spoc_scan::term(runtime).await?;
        let code = initial.term_code.clone();
        let name = initial.term_name.clone();
        (code, name, initial)
    };

    let courses = spoc_scan::courses(runtime, &term_code).await?;
    let mut seen_ids = HashSet::new();
    let mut collected = Vec::new();
    let mut deduplicated_count = 0usize;

    for page_num in 1..=50 {
        let page = spoc_scan::page(runtime, &initial_assignments, page_num, &courses).await?;
        for item in page.data.assignments {
            if seen_ids.insert(item.assignment_id.clone()) {
                collected.push(item);
            } else {
                deduplicated_count += 1;
            }
        }
        if let Ok(seq) = repo.current_mutation_seq() {
            emitter.on_batch_progress(Instant::now(), seq);
        }
        if page.has_next != Some(true) {
            break;
        }
    }

    if deduplicated_count > 0 {
        tracing::warn!(
            target: "ubaa::scanner::spoc",
            term = %term_code,
            deduplicated_count,
            "SPOC 扫描已按 assignment_id 去重并保留完整状态"
        );
    }

    let mut data = SpocAssignments {
        term_code: term_code.clone(),
        term_name,
        assignments: collected,
    };
    spoc_scan::sort(&mut data);

    let _ = repo.publish_or_commit(
        fence,
        &sel_scope,
        CachePayload::SpocSelection {
            term: term_code.clone(),
        },
        CacheObservation {
            source_at: now_secs,
            attempted_at: now_secs,
        },
        CacheCompleteness::Complete,
        Vec::new(),
    );

    let term_scope = CacheScope {
        route,
        query: CacheQuery::SpocTerm {
            term: term_code.clone(),
        },
    };
    let _ = repo.publish_or_commit(
        fence,
        &term_scope,
        CachePayload::SpocAssignments(data.clone()),
        CacheObservation {
            source_at: now_secs,
            attempted_at: now_secs,
        },
        CacheCompleteness::Complete,
        Vec::new(),
    );

    let mutation_seq = repo.current_mutation_seq().unwrap_or(0);
    let _ = deduplicated_count;
    emitter.finish(mutation_seq);

    Ok(SpocScanOutcome { data })
}
