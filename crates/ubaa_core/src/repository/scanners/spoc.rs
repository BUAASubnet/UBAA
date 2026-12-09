//! SPOC 自驱扫描器：扫描分页、去重 `assignment_id`（不因重复标为 `Incomplete`）并节流推送。

use std::collections::HashSet;
use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{CachePayload, CacheQuery, CacheScope, CacheWriteMode, ReadFence};
use crate::domain::SpocAssignments;
use crate::error::Result;
use crate::features::spoc::scan as spoc_scan;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::session::{ScanFence, ScanSession};

#[derive(Clone, Debug)]
pub struct SpocScanOutcome {
    pub complete: bool,
    pub selected_term: Option<String>,
    pub data: SpocAssignments,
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
    let route_fence = ScanFence::new(runtime, fence);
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

    let mut seen_ids = HashSet::new();
    let mut collected = Vec::new();
    let mut deduplicated_count = 0usize;
    let mut all_pages_complete = true;
    let mut reached_end = false;

    let scope = CacheScope {
        route,
        query: CacheQuery::SpocTerm {
            term: term_code.clone(),
        },
    };
    let mut session = ScanSession::new(repo, &route_fence, scope, "spoc", now_secs);
    if term_override.is_none() {
        session.track_spoc_selection();
    }

    let courses = spoc_scan::courses(runtime, &term_code).await?;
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
        if !collected.is_empty() {
            session.stage_partial(Instant::now(), || {
                let mut partial = SpocAssignments {
                    term_code: term_code.clone(),
                    term_name: term_name.clone(),
                    assignments: collected.clone(),
                };
                spoc_scan::sort(&mut partial);
                Ok(CachePayload::SpocAssignments(partial))
            })?;
        }
        if page.has_next != Some(true) {
            reached_end = page.has_next == Some(false);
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

    let complete = all_pages_complete && reached_end;
    let mode = if complete {
        CacheWriteMode::ReplaceComplete
    } else {
        CacheWriteMode::MergeSubscopes(Vec::new())
    };
    session.commit_final(CachePayload::SpocAssignments(data.clone()), mode)?;
    let selected_term = if term_override.is_none() {
        selected_term(repo, fence, route, now_secs)
    } else {
        None
    };
    Ok(SpocScanOutcome {
        complete,
        selected_term,
        data,
    })
}

fn selected_term(
    repo: &Repository,
    fence: Option<&ReadFence>,
    route: crate::domain::ConnectionMode,
    now_secs: i64,
) -> Option<String> {
    let record = repo
        .read_cache_with_fence(
            fence?,
            &CacheScope {
                route,
                query: CacheQuery::SpocSelection,
            },
            now_secs,
        )
        .ok()
        .flatten()?;
    if let CachePayload::SpocSelection { term } = record.payload {
        Some(term)
    } else {
        None
    }
}
