//! 同步 `BootstrapSnapshot`：启动零网络阻塞读取今日/本周课表、首页待办预览与资料。

use std::path::Path;

use chrono::{DateTime, Datelike, Duration, FixedOffset};

use crate::agenda::AgendaStore;
use crate::cache::{
    CachePayload, CacheQuery, CacheResult, CacheScope, CachedDisplayProfile, CachedMaskedProfile,
    OfflineRepository,
};
use crate::domain::{
    ConnectionMode, JudgeSubmissionStatus, PortalProfile, SpocSubmissionStatus, TodayClass,
    WeeklySchedule,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum HomeTodoSource {
    User,
    Spoc,
    Judge,
    Evaluation,
}

/// 首页待办预览条目（融合学校缓存待办与本地日程库）。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct HomeTodoPreviewItem {
    pub id: String,
    pub title: String,
    pub subtitle: Option<String>,
    pub due_at: Option<String>,
    pub completed: bool,
    pub source: HomeTodoSource,
}

/// 冷启动同步加载的离线基线快照（纯 SQLite 事务读取，零网络调用）。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct BootstrapSnapshot {
    pub today_schedule: Vec<TodayClass>,
    pub week_schedule: Option<WeeklySchedule>,
    pub home_todos: Vec<HomeTodoPreviewItem>,
    pub masked_profile: Option<CachedMaskedProfile>,
    pub display_profile: Option<CachedDisplayProfile>,
    pub campus_profile: Option<PortalProfile>,
    pub mutation_seq: u64,
    pub account_epoch: u64,
}

pub(crate) fn load_bootstrap_snapshot(
    repo: &mut OfflineRepository,
    agenda_db_path: Option<&Path>,
    now: DateTime<FixedOffset>,
    term_override: Option<&str>,
) -> CacheResult<BootstrapSnapshot> {
    let fence = repo.begin_fence()?;
    let now_secs = now.timestamp();
    let today_date = now.format("%Y-%m-%d").to_string();

    let (
        today_schedule,
        week_schedule,
        masked_profile,
        display_profile,
        campus_profile,
        mut home_todos,
    ) = repo.read_in_tx(|batch| {
        let today = if let Some(rec) = batch.read(
            &direct_scope(CacheQuery::ScheduleToday { date: today_date }),
            now_secs,
        )? && let CachePayload::Today(classes) = rec.payload
        {
            classes
        } else {
            Vec::new()
        };
        let week_schedule = load_active_week_schedule(batch, now, now_secs, term_override)?;
        let masked = load_masked_profile(batch, now_secs)?;
        let display = load_display_profile(batch, now_secs)?;
        let campus = load_campus_profile(batch, now_secs)?;
        let todos = collect_school_todos(batch, now_secs)?;
        Ok((today, week_schedule, masked, display, campus, todos))
    })?;

    append_agenda_todos(agenda_db_path, repo.account_alias(), now, &mut home_todos);
    let _weekday = now.date_naive().weekday();
    Ok(BootstrapSnapshot {
        today_schedule,
        week_schedule,
        home_todos,
        masked_profile,
        display_profile,
        campus_profile,
        mutation_seq: fence.started_seq,
        account_epoch: fence.account_epoch,
    })
}

const fn direct_scope(query: CacheQuery) -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query,
    }
}

fn load_active_week_schedule(
    batch: &mut crate::cache::ReadBatch<'_>,
    now: DateTime<FixedOffset>,
    now_secs: i64,
    term_override: Option<&str>,
) -> CacheResult<Option<WeeklySchedule>> {
    let terms = if let Some(rec) = batch.read(&direct_scope(CacheQuery::ScheduleTerms), now_secs)?
        && let CachePayload::Terms(terms) = rec.payload
    {
        terms
    } else {
        Vec::new()
    };
    let active_term = term_override.map(str::to_owned).or_else(|| {
        terms
            .iter()
            .find(|t| t.selected)
            .map(|t| t.item_code.clone())
    });
    let Some(term) = active_term else {
        return Ok(None);
    };
    let Some(weeks_rec) = batch.read(
        &direct_scope(CacheQuery::ScheduleWeeks { term: term.clone() }),
        now_secs,
    )?
    else {
        return Ok(None);
    };
    let CachePayload::Weeks(weeks) = weeks_rec.payload else {
        return Ok(None);
    };
    let Some(current_week) = weeks.iter().find(|w| {
        let start = chrono::NaiveDate::parse_from_str(&w.start_date, "%Y-%m-%d").ok();
        let end = chrono::NaiveDate::parse_from_str(&w.end_date, "%Y-%m-%d").ok();
        matches!((start, end), (Some(s), Some(e)) if now.date_naive() >= s && now.date_naive() <= e)
    }) else {
        return Ok(None);
    };
    let Some(active_week_record) = batch.read(
        &direct_scope(CacheQuery::ScheduleWeek {
            term,
            week: current_week.serial_number,
        }),
        now_secs,
    )?
    else {
        return Ok(None);
    };
    let CachePayload::Week(week) = active_week_record.payload else {
        return Ok(None);
    };
    Ok(Some(week))
}

fn load_masked_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<CachedMaskedProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::MaskedProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::MaskedProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn load_display_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<CachedDisplayProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::DisplayProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::DisplayProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn load_campus_profile(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Option<PortalProfile>> {
    Ok(batch
        .read(&direct_scope(CacheQuery::CampusProfile), now_secs)?
        .and_then(|rec| {
            if let CachePayload::CampusProfile(v) = rec.payload {
                Some(v)
            } else {
                None
            }
        }))
}

fn collect_school_todos(
    batch: &mut crate::cache::ReadBatch<'_>,
    now_secs: i64,
) -> CacheResult<Vec<HomeTodoPreviewItem>> {
    let mut todos = Vec::new();
    if let Some(spoc_sel) = batch.read(&direct_scope(CacheQuery::SpocSelection), now_secs)?
        && let CachePayload::SpocSelection { term } = spoc_sel.payload
        && let Some(spoc_rec) =
            batch.read(&direct_scope(CacheQuery::SpocTerm { term }), now_secs)?
        && let CachePayload::SpocAssignments(spoc) = spoc_rec.payload
    {
        for item in spoc.assignments.into_iter().take(5) {
            let completed = item.submission_status == SpocSubmissionStatus::Submitted;
            todos.push(HomeTodoPreviewItem {
                id: format!("spoc:{}", item.assignment_id),
                title: item.title,
                subtitle: Some(item.course_name),
                due_at: item.due_time,
                completed,
                source: HomeTodoSource::Spoc,
            });
        }
    }
    if let Some(judge_rec) = batch.read(
        &direct_scope(CacheQuery::JudgeSummaries {
            include_expired: false,
        }),
        now_secs,
    )? && let CachePayload::JudgeSummaries(summaries) = judge_rec.payload
    {
        for item in summaries.into_iter().take(5) {
            let completed = item.submission_status == JudgeSubmissionStatus::Submitted;
            todos.push(HomeTodoPreviewItem {
                id: format!("judge:{}:{}", item.course_id, item.assignment_id),
                title: item.title,
                subtitle: Some(item.course_name),
                due_at: item.due_time,
                completed,
                source: HomeTodoSource::Judge,
            });
        }
    }
    if let Some(eval_rec) = batch.read(&direct_scope(CacheQuery::EvaluationCurrent), now_secs)?
        && let CachePayload::EvaluationCurrent(eval) = eval_rec.payload
    {
        for course in eval.courses.into_iter().filter(|c| !c.is_evaluated).take(3) {
            todos.push(HomeTodoPreviewItem {
                id: format!("eval:{}", course.id),
                title: course.kcmc,
                subtitle: Some(course.bpmc),
                due_at: None,
                completed: false,
                source: HomeTodoSource::Evaluation,
            });
        }
    }
    Ok(todos)
}

fn append_agenda_todos(
    agenda_db_path: Option<&Path>,
    account_alias: &str,
    now: DateTime<FixedOffset>,
    home_todos: &mut Vec<HomeTodoPreviewItem>,
) {
    if let Some(path) = agenda_db_path
        && path.exists()
        && let Ok(agenda_store) = AgendaStore::open(path, account_alias)
        && let Ok(items) =
            agenda_store.query(now.date_naive(), now.date_naive() + Duration::days(30))
    {
        for item in items.into_iter().take(10) {
            let due_at = item
                .content
                .due
                .as_ref()
                .or(item.content.start.as_ref())
                .map(|t| t.datetime.to_rfc3339());
            let completed = item.completed_at.is_some();
            home_todos.push(HomeTodoPreviewItem {
                id: item.item_id.to_string(),
                title: item.content.title,
                subtitle: None,
                due_at,
                completed,
                source: HomeTodoSource::User,
            });
        }
    }
}
