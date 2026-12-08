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

/// 请求日期命中的课表，保留原始观测时间和完整度。
#[derive(Clone, Debug, PartialEq)]
pub struct CachedTodaySchedule {
    pub classes: Vec<TodayClass>,
    pub date: String,
    pub fetched_at: i64,
    pub complete: bool,
}

/// 冷启动同步加载的离线基线快照（纯 SQLite 事务读取，零网络调用）。
#[derive(Clone, Debug, Default, PartialEq)]
pub struct BootstrapSnapshot {
    pub today_schedule: Option<CachedTodaySchedule>,
    pub week_schedule: Option<WeeklySchedule>,
    pub home_todos: Vec<HomeTodoPreviewItem>,
    pub masked_profile: Option<CachedMaskedProfile>,
    pub display_profile: Option<CachedDisplayProfile>,
    pub campus_profile: Option<PortalProfile>,
    pub mutation_seq: u64,
    pub agenda_change_fingerprint: u64,
    pub account_epoch: u64,
}

pub(crate) fn load_bootstrap_snapshot(
    repo: &mut OfflineRepository,
    agenda_db_path: Option<&Path>,
    now: DateTime<FixedOffset>,
    term_override: Option<&str>,
) -> CacheResult<BootstrapSnapshot> {
    let watermark = repo.storage_watermark()?;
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
        let mut imported_cache = ImportedScheduleCache::default();
        let scope = direct_scope(CacheQuery::ScheduleToday {
            date: today_date.clone(),
        });
        let record = match batch.read(&scope, now_secs)? {
            Some(record) => Some(record),
            None => match read_imported_once(batch, &mut imported_cache, now_secs)? {
                Some(imported) => {
                    crate::cache::project_imported_schedule(imported, scope, now_secs)?
                }
                None => None,
            },
        };
        let today = record.and_then(|record| {
            let CachePayload::Today(classes) = record.payload else {
                return None;
            };
            Some(CachedTodaySchedule {
                classes,
                date: today_date,
                fetched_at: record.fetched_at,
                complete: record.completeness == crate::cache::CacheCompleteness::Complete,
            })
        });
        let week_schedule =
            load_active_week_schedule(batch, &mut imported_cache, now, now_secs, term_override)?;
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
        agenda_change_fingerprint: watermark.agenda_change_fingerprint,
        account_epoch: fence.account_epoch,
    })
}

const fn direct_scope(query: CacheQuery) -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query,
    }
}

#[derive(Default)]
struct ImportedScheduleCache {
    loaded: bool,
    record: Option<crate::cache::CacheRecord>,
}

fn read_imported_once<'a>(
    batch: &mut crate::cache::ReadBatch<'_>,
    slot: &'a mut ImportedScheduleCache,
    now_secs: i64,
) -> CacheResult<Option<&'a crate::cache::CacheRecord>> {
    if !slot.loaded {
        slot.record = batch.read(&direct_scope(CacheQuery::ImportedSchedules), now_secs)?;
        slot.loaded = true;
    }
    Ok(slot.record.as_ref())
}

fn load_active_week_schedule(
    batch: &mut crate::cache::ReadBatch<'_>,
    imported_cache: &mut ImportedScheduleCache,
    now: DateTime<FixedOffset>,
    now_secs: i64,
    term_override: Option<&str>,
) -> CacheResult<Option<WeeklySchedule>> {
    let terms = if let Some(rec) = batch.read(&direct_scope(CacheQuery::ScheduleTerms), now_secs)?
        && let CachePayload::Terms(terms) = rec.payload
    {
        terms
    } else if let Some(imported) = read_imported_once(batch, imported_cache, now_secs)?
        && let Some(projected) = crate::cache::project_imported_schedule(
            imported,
            direct_scope(CacheQuery::ScheduleTerms),
            now_secs,
        )?
        && let CachePayload::Terms(terms) = projected.payload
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
    let weeks_rec = if let Some(rec) = batch.read(
        &direct_scope(CacheQuery::ScheduleWeeks { term: term.clone() }),
        now_secs,
    )? {
        Some(rec)
    } else if let Some(imported) = read_imported_once(batch, imported_cache, now_secs)? {
        crate::cache::project_imported_schedule(
            imported,
            direct_scope(CacheQuery::ScheduleWeeks { term: term.clone() }),
            now_secs,
        )?
    } else {
        None
    };
    let Some(CachePayload::Weeks(weeks)) = weeks_rec.map(|rec| rec.payload) else {
        return Ok(None);
    };
    let Some(current_week) = weeks.iter().find(|w| {
        let start = chrono::NaiveDate::parse_from_str(&w.start_date, "%Y-%m-%d").ok();
        let end = chrono::NaiveDate::parse_from_str(&w.end_date, "%Y-%m-%d").ok();
        matches!((start, end), (Some(s), Some(e)) if now.date_naive() >= s && now.date_naive() <= e)
    }) else {
        return Ok(None);
    };
    let active_week_record = if let Some(rec) = batch.read(
        &direct_scope(CacheQuery::ScheduleWeek {
            term: term.clone(),
            week: current_week.serial_number,
        }),
        now_secs,
    )? {
        Some(rec)
    } else if let Some(imported) = read_imported_once(batch, imported_cache, now_secs)? {
        crate::cache::project_imported_schedule(
            imported,
            direct_scope(CacheQuery::ScheduleWeek {
                term,
                week: current_week.serial_number,
            }),
            now_secs,
        )?
    } else {
        None
    };
    let Some(CachePayload::Week(week)) = active_week_record.map(|rec| rec.payload) else {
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

fn is_not_overdue(due_time: Option<&str>, now_secs: i64) -> bool {
    let Some(raw) = due_time.map(str::trim).filter(|s| !s.is_empty()) else {
        return true;
    };
    let parsed = chrono::NaiveDateTime::parse_from_str(raw, "%Y-%m-%d %H:%M:%S")
        .or_else(|_| chrono::NaiveDateTime::parse_from_str(raw, "%Y-%m-%d %H:%M"))
        .or_else(|_| chrono::NaiveDateTime::parse_from_str(raw, "%Y/%m/%d %H:%M:%S"))
        .or_else(|_| chrono::NaiveDateTime::parse_from_str(raw, "%Y/%m/%d %H:%M"));
    let Ok(dt) = parsed else {
        return true;
    };
    // 学校业务截止时间为东八区（Asia/Shanghai, UTC+8）。
    let due_utc_secs = dt.and_utc().timestamp() - 8 * 3600;
    due_utc_secs >= now_secs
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
        for item in spoc
            .assignments
            .into_iter()
            .filter(|item| {
                item.submission_status != SpocSubmissionStatus::Submitted
                    && is_not_overdue(item.due_time.as_deref(), now_secs)
            })
            .take(5)
        {
            todos.push(HomeTodoPreviewItem {
                id: format!("spoc:{}", item.assignment_id),
                title: item.title,
                subtitle: Some(item.course_name),
                due_at: item.due_time,
                completed: false,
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
        for item in summaries
            .into_iter()
            .filter(|item| {
                item.submission_status != JudgeSubmissionStatus::Submitted
                    && is_not_overdue(item.due_time.as_deref(), now_secs)
            })
            .take(5)
        {
            todos.push(HomeTodoPreviewItem {
                id: format!("judge:{}:{}", item.course_id, item.assignment_id),
                title: item.title,
                subtitle: Some(item.course_name),
                due_at: item.due_time,
                completed: false,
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

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cache::{CacheCompleteness, CacheKey, CacheLimits, CachedSemesterSchedule};
    use crate::domain::{CourseClass, Term, Week};
    use chrono::TimeZone;
    use std::collections::BTreeMap;

    #[test]
    fn bootstrap_snapshot_falls_back_to_imported_schedules_when_daily_and_weekly_records_missing() {
        let dir = crate::test_tmp::test_temp_dir("ubaa_bootstrap_imported_fallback").unwrap();
        let mut repo = OfflineRepository::open(
            &dir,
            "0123456789abcdef0123456789abcdef",
            CacheKey::new([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let term = Term {
            item_code: "2026-2027-1".to_owned(),
            item_name: "2026秋".to_owned(),
            selected: true,
            item_index: 0,
        };
        let week = Week {
            term: "2026-2027-1".to_owned(),
            name: "第1周".to_owned(),
            serial_number: 1,
            cur_week: false,
            start_date: "2026-09-07".to_owned(),
            end_date: "2026-09-13".to_owned(),
        };
        let mut schedule = WeeklySchedule::default();
        schedule.arranged_list.push(CourseClass {
            course_name: "编译原理".to_owned(),
            course_code: "B3I001".to_owned(),
            day_of_week: Some(1),
            begin_time: Some("08:00".to_owned()),
            end_time: Some("09:35".to_owned()),
            place_name: Some("沙河J3-101".to_owned()),
            ..Default::default()
        });
        let mut schedules = BTreeMap::new();
        schedules.insert(1, schedule);
        let semester = CachedSemesterSchedule::new(
            "2026-2027-1".to_owned(),
            vec![term],
            vec![week],
            schedules,
            1_700_000_000,
        )
        .unwrap();
        let ticket = repo
            .begin_read(CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::ImportedSchedules,
            })
            .unwrap();
        let _ = repo
            .publish(
                &ticket,
                CachePayload::ImportedSchedules(vec![semester]),
                1_700_000_000,
                CacheCompleteness::Complete,
            )
            .unwrap();

        let monday = FixedOffset::east_opt(8 * 3600)
            .unwrap()
            .with_ymd_and_hms(2026, 9, 7, 7, 30, 0)
            .unwrap();
        let snap = load_bootstrap_snapshot(&mut repo, None, monday, None).unwrap();
        assert_eq!(snap.today_schedule.as_ref().unwrap().classes.len(), 1);
        assert_eq!(
            snap.today_schedule.as_ref().unwrap().classes[0].biz_name,
            "编译原理"
        );
        assert!(snap.week_schedule.is_some());
        assert_eq!(
            snap.week_schedule.unwrap().arranged_list[0].course_name,
            "编译原理"
        );
    }

    #[test]
    fn 首页待办过滤早于当前时间的逾期作业且保留未来与无截止项() {
        let now_shanghai = FixedOffset::east_opt(8 * 3600)
            .unwrap()
            .with_ymd_and_hms(2026, 9, 21, 12, 0, 0)
            .unwrap()
            .timestamp();
        assert!(!is_not_overdue(Some("2026-09-20 23:59:00"), now_shanghai));
        assert!(!is_not_overdue(Some("2026-09-21 11:59"), now_shanghai));
        assert!(is_not_overdue(Some("2026-09-21 12:00:00"), now_shanghai));
        assert!(is_not_overdue(Some("2026-09-25 23:59:00"), now_shanghai));
        assert!(is_not_overdue(None, now_shanghai));
    }
}
