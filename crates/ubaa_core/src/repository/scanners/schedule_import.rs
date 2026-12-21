//! 课表按周扫描，完整学期在写事务内合并到 `user_state`。
use std::collections::BTreeMap;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheScope, CacheWriteMode,
    CachedSemesterSchedule, ReadFence,
};
use crate::error::{Result, UbaaError};
use crate::features::schedule;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::session::{ScanFence, import_error};

pub(crate) async fn run_schedule_import_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    term: &str,
    now_secs: i64,
) -> Result<CachedSemesterSchedule> {
    let Some(fence) = fence else {
        crate::features::require_session(runtime)?;
        return Err(import_error(CacheError::Unavailable));
    };
    let route_fence = ScanFence::new(runtime, Some(fence));
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Byxt).lock().await;

    let route = runtime.mode();
    let observe_revision = || {
        repo.with_sqlite(|repo| repo.revision_with_fence(fence))
            .map_err(import_error)
    };
    let terms_revision = observe_revision()?;
    let terms = schedule::get_terms(runtime).await?;
    let terms_observation = (chrono::Utc::now().timestamp(), terms_revision);
    let weeks_revision = observe_revision()?;
    let selected_weeks = CachedSemesterSchedule::normalized_weeks(
        term,
        schedule::get_weeks_for_import(runtime, term).await?,
    )
    .map_err(|_| UbaaError::invalid_input("导入课表周次数据无效"))?;
    let weeks_observation = (chrono::Utc::now().timestamp(), weeks_revision);
    if !terms.iter().any(|item| item.item_code == term) {
        return Err(UbaaError::invalid_input("导入课表学期无效"));
    }
    let mut schedules = BTreeMap::new();
    let mut observations = BTreeMap::new();
    let progress = |completed_weeks| {
        route_fence.with_current(|| {
            repo.events()
                .emit(crate::events::CoreEvent::ScheduleImportProgress {
                    term: term.to_owned(),
                    completed_weeks,
                    total_weeks: selected_weeks.len(),
                });
        })
    };
    progress(0)?;
    for (index, week) in selected_weeks.iter().enumerate() {
        let revision = observe_revision()?;
        let weekly = schedule::get_week_for_import(runtime, term, week.serial_number).await?;
        schedules.insert(week.serial_number, weekly);
        observations.insert(
            week.serial_number,
            (chrono::Utc::now().timestamp(), revision),
        );
        progress(index + 1)?;
    }

    let semester = CachedSemesterSchedule::new(
        term.to_owned(),
        terms,
        selected_weeks,
        schedules,
        chrono::Utc::now().timestamp(),
    )
    .and_then(|semester| semester.with_observations(weeks_observation, observations))
    .and_then(|semester| semester.with_terms_observation(terms_observation))
    .map_err(|_| UbaaError::invalid_input("导入课表学期或周次数据无效"))?;
    route_fence.with_current(|| {
        let outcome = repo
            .modify_with_fence(
                fence,
                &CacheScope {
                    route,
                    query: CacheQuery::ImportedSchedules,
                },
                CacheObservation {
                    source_at: now_secs,
                    attempted_at: now_secs,
                },
                CacheWriteMode::ReplaceComplete,
                |current| {
                    let mut values = if let Some(record) = current {
                        let CachePayload::ImportedSchedules(values) = &record.payload else {
                            return Err(CacheError::Corrupt);
                        };
                        values.clone()
                    } else {
                        Vec::new()
                    };
                    values.retain(|value| value.term_code != term);
                    values.push(semester.clone());
                    Ok(Some(CachePayload::ImportedSchedules(values)))
                },
            )
            .map_err(import_error)?;
        repo.events()
            .emit(crate::events::CoreEvent::ResourceUpdated {
                resource: "schedule_import".into(),
                scope_key: Some(term.to_owned()),
                mutation_seq: outcome.mutation_seq,
                batch_final: true,
            });
        Ok(semester)
    })?
}
