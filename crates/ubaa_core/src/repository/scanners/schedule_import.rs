//! 课表按周扫描，完整学期在写事务内合并到 `user_state`。
use std::collections::BTreeMap;
use std::time::Instant;

use crate::auth::tree::{AuthTree, SubsystemKind};
use crate::cache::{
    CacheError, CachePayload, CacheQuery, CacheScope, CachedSemesterSchedule, ReadFence,
};
use crate::error::{Result, UbaaError};
use crate::features::schedule;
use crate::repository::Repository;
use crate::runtime::ClientRuntime;

use super::session::{ScanFence, ScanSession};

pub(crate) async fn run_schedule_import_scan(
    runtime: &mut ClientRuntime,
    auth: &AuthTree,
    repo: &Repository,
    fence: Option<&ReadFence>,
    term: &str,
    now_secs: i64,
) -> Result<CachedSemesterSchedule> {
    if fence.is_none() {
        crate::features::require_session(runtime)?;
        return Err(super::session::import_error(CacheError::Unavailable));
    }
    let route_fence = ScanFence::new(runtime, fence);
    let _l2_guard = auth.subsystem_gate(SubsystemKind::Byxt).lock().await;

    let route = runtime.mode();
    let mut session = ScanSession::new(
        repo,
        &route_fence,
        CacheScope {
            route,
            query: CacheQuery::ScheduleImport {
                term: term.to_owned(),
            },
        },
        "schedule_import",
        now_secs,
    );
    let terms_revision = session.observe_revision();
    let terms = schedule::get_terms(runtime).await?;
    let terms_observation = (chrono::Utc::now().timestamp(), terms_revision);
    let weeks_revision = session.observe_revision();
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
        let revision = session.observe_revision();
        let weekly = schedule::get_week_for_import(runtime, term, week.serial_number).await?;
        schedules.insert(week.serial_number, weekly);
        observations.insert(
            week.serial_number,
            (chrono::Utc::now().timestamp(), revision),
        );
        progress(index + 1)?;
        session.stage_partial(Instant::now(), || {
            CachedSemesterSchedule::new(
                term.to_owned(),
                terms.clone(),
                selected_weeks[..=index].to_vec(),
                schedules.clone(),
                now_secs,
            )
            .map(|partial| CachePayload::ImportedSchedules(vec![partial]))
        })?;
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
    session.modify_final(|current| {
        let mut values = if let Some(record) = current {
            let CachePayload::ImportedSchedules(values) = &record.payload else {
                return Err(CacheError::Corrupt)?;
            };
            values.clone()
        } else {
            Vec::new()
        };
        values.retain(|value| value.term_code != term);
        values.push(semester.clone());
        Ok(Some(CachePayload::ImportedSchedules(values)))
    })?;
    Ok(semester)
}
