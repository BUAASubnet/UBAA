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
    let mut all_pages_complete = true;
    let mut reached_end = false;

    let persist_ctx = SpocPersistCtx {
        repo,
        fence,
        route,
        update_selection: term_override.is_none(),
        term_code: &term_code,
        now_secs,
    };

    for page_num in 1..=200 {
        let page = spoc_scan::page(runtime, &initial_assignments, page_num, &courses).await?;
        if !page.complete {
            all_pages_complete = false;
        }
        for item in page.data.assignments {
            if seen_ids.insert(item.assignment_id.clone()) {
                collected.push(item);
            } else {
                deduplicated_count += 1;
            }
        }
        let now = Instant::now();
        if emitter.should_emit_progress(now) && !collected.is_empty() {
            let mut partial = SpocAssignments {
                term_code: term_code.clone(),
                term_name: term_name.clone(),
                assignments: collected.clone(),
            };
            spoc_scan::sort(&mut partial);
            persist_ctx.persist(partial, CacheCompleteness::Partial);
            if let Ok(seq) = repo.current_mutation_seq() {
                emitter.on_batch_progress(now, seq);
            }
        }
        if page.has_next != Some(true) {
            reached_end = true;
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

    let completeness = if all_pages_complete && reached_end {
        CacheCompleteness::Complete
    } else {
        CacheCompleteness::Partial
    };

    persist_ctx.persist(data.clone(), completeness);

    let mutation_seq = repo.current_mutation_seq().unwrap_or(0);
    emitter.finish(mutation_seq);

    Ok(SpocScanOutcome { data })
}

struct SpocPersistCtx<'a> {
    repo: &'a Repository,
    fence: Option<&'a ReadFence>,
    route: crate::domain::ConnectionMode,
    update_selection: bool,
    term_code: &'a str,
    now_secs: i64,
}

impl SpocPersistCtx<'_> {
    fn persist(&self, data: SpocAssignments, completeness: CacheCompleteness) {
        let obs = CacheObservation {
            source_at: self.now_secs,
            attempted_at: self.now_secs,
        };
        if self.update_selection {
            let sel_scope = CacheScope {
                route: self.route,
                query: CacheQuery::SpocSelection,
            };
            let _ = self.repo.publish_or_commit(
                self.fence,
                &sel_scope,
                CachePayload::SpocSelection {
                    term: self.term_code.to_owned(),
                },
                obs,
                CacheCompleteness::Complete,
                Vec::new(),
            );
        }
        let term_scope = CacheScope {
            route: self.route,
            query: CacheQuery::SpocTerm {
                term: self.term_code.to_owned(),
            },
        };
        let _ = self.repo.publish_or_commit(
            self.fence,
            &term_scope,
            CachePayload::SpocAssignments(data),
            obs,
            completeness,
            Vec::new(),
        );
    }
}
