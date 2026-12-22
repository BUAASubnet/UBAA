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

struct ImportedTermData {
    terms: Vec<crate::domain::Term>,
    terms_observation: (i64, i64),
    weeks_observation: (i64, i64),
    selected_weeks: Vec<crate::domain::Week>,
    schedules: BTreeMap<i32, crate::domain::WeeklySchedule>,
    observations: BTreeMap<i32, (i64, i64)>,
}

fn emit_import_progress(
    route_fence: &ScanFence<'_>,
    repo: &Repository,
    term: &str,
    completed_weeks: usize,
    total_weeks: usize,
) -> Result<()> {
    route_fence.with_current(|| {
        repo.events()
            .emit(crate::events::CoreEvent::ScheduleImportProgress {
                term: term.to_owned(),
                completed_weeks,
                total_weeks,
            });
    })
}

async fn scan_graduate_semester(
    runtime: &mut ClientRuntime,
    route_fence: &ScanFence<'_>,
    repo: &Repository,
    term: &str,
    terms_revision: i64,
) -> Result<ImportedTermData> {
    let (terms, raw_weeks, mut grad_schedules) =
        schedule::fetch_graduate_semester_for_import(runtime, term).await?;
    let now_obs = chrono::Utc::now().timestamp();
    let terms_observation = (now_obs, terms_revision);
    let selected_weeks = CachedSemesterSchedule::normalized_weeks(term, raw_weeks)
        .map_err(|_| UbaaError::invalid_input("导入课表周次数据无效"))?;
    if !terms.iter().any(|item| item.item_code == term) {
        return Err(UbaaError::invalid_input("导入课表学期无效"));
    }
    let total = selected_weeks.len();
    emit_import_progress(route_fence, repo, term, 0, total)?;
    let mut schedules = BTreeMap::new();
    let mut observations = BTreeMap::new();
    for week in &selected_weeks {
        if let Some(weekly) = grad_schedules.remove(&week.serial_number) {
            schedules.insert(week.serial_number, weekly);
            observations.insert(week.serial_number, (now_obs, terms_revision));
        }
    }
    emit_import_progress(route_fence, repo, term, total, total)?;
    Ok(ImportedTermData {
        terms,
        terms_observation,
        weeks_observation: terms_observation,
        selected_weeks,
        schedules,
        observations,
    })
}

async fn scan_undergraduate_semester(
    runtime: &mut ClientRuntime,
    route_fence: &ScanFence<'_>,
    repo: &Repository,
    fence: &ReadFence,
    term: &str,
    terms_revision: i64,
) -> Result<ImportedTermData> {
    let observe_revision = || {
        repo.with_sqlite(|repo| repo.revision_with_fence(fence))
            .map_err(import_error)
    };
    // `get_terms` 已完成本科生教务门户探活，后续周次与单周导入直接复用已激活的门户会话，
    // 仅在遇认证失效时自动回退重探，避免每学期扫描多发 20+ 次 `currentUser.do`。
    let terms = schedule::get_terms(runtime).await?;
    let terms_observation = (chrono::Utc::now().timestamp(), terms_revision);
    let weeks_revision = observe_revision()?;
    let selected_weeks = CachedSemesterSchedule::normalized_weeks(
        term,
        schedule::get_weeks_for_import(runtime, term, true).await?,
    )
    .map_err(|_| UbaaError::invalid_input("导入课表周次数据无效"))?;
    let weeks_observation = (chrono::Utc::now().timestamp(), weeks_revision);
    if !terms.iter().any(|item| item.item_code == term) {
        return Err(UbaaError::invalid_input("导入课表学期无效"));
    }
    let mut schedules = BTreeMap::new();
    let mut observations = BTreeMap::new();
    let total = selected_weeks.len();
    emit_import_progress(route_fence, repo, term, 0, total)?;
    for (index, week) in selected_weeks.iter().enumerate() {
        let revision = observe_revision()?;
        let weekly = schedule::get_week_for_import(runtime, term, week.serial_number, true).await?;
        schedules.insert(week.serial_number, weekly);
        observations.insert(
            week.serial_number,
            (chrono::Utc::now().timestamp(), revision),
        );
        emit_import_progress(route_fence, repo, term, index + 1, total)?;
    }
    Ok(ImportedTermData {
        terms,
        terms_observation,
        weeks_observation,
        selected_weeks,
        schedules,
        observations,
    })
}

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
    let is_graduate = crate::features::academic::identity(runtime).await?
        == crate::features::academic::StudentKind::Graduate;
    let terms_revision = repo
        .with_sqlite(|repo| repo.revision_with_fence(fence))
        .map_err(import_error)?;
    let scanned = if is_graduate {
        scan_graduate_semester(runtime, &route_fence, repo, term, terms_revision).await?
    } else {
        scan_undergraduate_semester(runtime, &route_fence, repo, fence, term, terms_revision)
            .await?
    };

    let semester = CachedSemesterSchedule::new(
        term.to_owned(),
        scanned.terms,
        scanned.selected_weeks,
        scanned.schedules,
        chrono::Utc::now().timestamp(),
    )
    .and_then(|semester| {
        semester.with_observations(scanned.weeks_observation, scanned.observations)
    })
    .and_then(|semester| semester.with_terms_observation(scanned.terms_observation))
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
