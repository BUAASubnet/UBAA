//! 20 周课表导入自驱扫描器：将全部教学周持久化到不可淘汰 `user_state`。

use std::collections::BTreeMap;
use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheScope,
    CachedSemesterSchedule, ReadFence,
};
use crate::error::Result;
use crate::features::schedule;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::BatchEmitter;

pub(crate) async fn run_schedule_import_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    term: &str,
    now_secs: i64,
) -> Result<CachedSemesterSchedule> {
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Byxt).lock().await;

    let route = runtime.mode();
    let imported_scope = CacheScope {
        route,
        query: CacheQuery::ImportedSchedules,
    };
    let existing = match repo.read_cache(&imported_scope, now_secs) {
        Ok(Some(rec)) => {
            if let CachePayload::ImportedSchedules(values) = rec.payload {
                values
            } else {
                Vec::new()
            }
        }
        _ => Vec::new(),
    };
    let had_local_cache = existing.iter().any(|s| s.term_code == term);
    let mut emitter = BatchEmitter::new(repo.events(), "schedule_import", had_local_cache);

    let terms = schedule::get_terms(runtime).await?;
    let weeks = schedule::get_weeks_for_import(runtime, term).await?;
    let selected_weeks: Vec<_> = weeks.into_iter().take(20).collect();
    let mut schedules = BTreeMap::new();
    for week in &selected_weeks {
        let weekly = schedule::get_week_for_import(runtime, term, week.serial_number).await?;
        schedules.insert(week.serial_number, weekly);
        if let Ok(seq) = repo.current_mutation_seq() {
            emitter.on_batch_progress(Instant::now(), seq);
        }
    }

    let semester =
        CachedSemesterSchedule::new(term.to_owned(), terms, selected_weeks, schedules, now_secs)
            .map_err(|_| crate::error::UbaaError::invalid_input("导入课表学期或周次数据无效"))?;

    let mut all_semesters = existing;
    all_semesters.retain(|s| s.term_code != term);
    all_semesters.push(semester.clone());

    let _ = repo.publish_or_commit(
        fence,
        &imported_scope,
        CachePayload::ImportedSchedules(all_semesters),
        CacheObservation {
            source_at: now_secs,
            attempted_at: now_secs,
        },
        CacheCompleteness::Complete,
        Vec::new(),
    );

    let mutation_seq = repo.current_mutation_seq().unwrap_or(0);
    emitter.finish(mutation_seq);
    Ok(semester)
}
