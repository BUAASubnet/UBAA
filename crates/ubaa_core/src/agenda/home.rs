//! 首页复用学校投影，不读取学校或业务缓存，也不伪造缓存观察时间。
use super::{AgendaStore, SchoolAgendaContext, expand_agenda, projection, school};
use crate::{
    cache::{
        CacheError, CacheResult, CachedBykcChosenCourse, CachedCgyyOrder, CachedSemesterSchedule,
        CachedSigninClass, CachedYgdkOverview,
    },
    domain::agenda::{
        AgendaEntry, AgendaEntryItem, AgendaItem, AgendaKind, AgendaOccurrence, AgendaTime,
        SchoolAgendaItem, SchoolAgendaOverlay,
    },
    domain::{
        Exam, JudgeAssignmentSummary, JudgeSubmissionStatus, SpocAssignmentSummary,
        SpocSubmissionStatus, Week,
    },
};
use chrono::{Duration, NaiveDate};
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

#[derive(Clone, Debug)]
pub enum HomeAgendaRead {
    Bykc(Vec<CachedBykcChosenCourse>),
    Spoc(Vec<SpocAssignmentSummary>),
    Judge(Vec<JudgeAssignmentSummary>),
    Cgyy(Vec<CachedCgyyOrder>),
    HangzhouCgyy(Vec<CachedCgyyOrder>),
    Signin {
        date: NaiveDate,
        fresh: bool,
        classes: Vec<CachedSigninClass>,
    },
    Exam {
        term: String,
        exams: Vec<Exam>,
    },
    Ygdk(CachedYgdkOverview),
}
/// 将当次已取得的公开读结果投影为首页待办。输入没有学校写资格或缓存时间。
/// 可选日程库仅用于同账号本地覆盖，宿主负责账号与读取代次核对。
///
/// # Errors
/// 校园时间非法、数量超限或日程库不可读时返回本地错误。
pub fn project_home_agenda(
    reads: &[HomeAgendaRead],
    context: &SchoolAgendaContext,
    agenda: Option<&AgendaStore>,
) -> CacheResult<Vec<AgendaEntry>> {
    if let Some(agenda) = agenda {
        agenda.access(true, false, |data| project_rows(reads, context, Some(data)))
    } else {
        project_rows(reads, context, None)
    }
}

pub(crate) fn project_saved_home(
    reads: &[HomeAgendaRead],
    context: &SchoolAgendaContext,
    user: &crate::sync::UserDb,
) -> CacheResult<Vec<AgendaEntry>> {
    let data = user.access(true, false, |tx| {
        super::sqlite::load(tx, user.account_alias())
    })?;
    if !data.active {
        return Err(CacheError::Inactive);
    }
    project_rows(reads, context, Some(&data))
}

fn project_rows(
    reads: &[HomeAgendaRead],
    context: &SchoolAgendaContext,
    data: Option<&super::store::AgendaData>,
) -> CacheResult<Vec<AgendaEntry>> {
    if !context.now.valid() {
        return Err(CacheError::InvalidInput);
    }
    let now = context.now;
    let mut items = Vec::new();
    let mut reopened = BTreeSet::new();
    for read in reads {
        match read {
            HomeAgendaRead::Bykc(v) => items.extend(v.iter().filter_map(|v| school::bykc(v, now))),
            HomeAgendaRead::Spoc(v) => {
                for v in v {
                    let mut pending = v.clone();
                    pending.submission_status = SpocSubmissionStatus::Unsubmitted;
                    if let Some(p) = school::spoc(&pending, now).filter(|p| p.home_todo) {
                        reopened.insert((p.key.source, p.key.upstream_id));
                    }
                    items.extend(school::spoc(v, now));
                }
            }
            HomeAgendaRead::Judge(v) => {
                for v in v {
                    let mut pending = v.clone();
                    pending.submission_status = JudgeSubmissionStatus::Unsubmitted;
                    if let Some(p) = school::judge(&pending, now).filter(|p| p.home_todo) {
                        reopened.insert((p.key.source, p.key.upstream_id));
                    }
                    items.extend(school::judge(v, now));
                }
            }
            HomeAgendaRead::Cgyy(v) => {
                items.extend(v.iter().filter_map(|v| school::cgyy(v, now, false)));
            }
            HomeAgendaRead::HangzhouCgyy(v) => {
                items.extend(v.iter().filter_map(|v| school::cgyy(v, now, true)));
            }
            HomeAgendaRead::Signin {
                date,
                classes,
                fresh,
            } => items.extend(classes.iter().filter_map(|v| signin(v, *date, now, *fresh))),
            HomeAgendaRead::Exam { term, exams } => {
                items.extend(exams.iter().filter_map(|v| school::exam(v, term, now)));
            }
            HomeAgendaRead::Ygdk(v) => {
                if let Some(week) = current_week(context.current_week.as_ref(), now) {
                    items.extend(school::ygdk(v, &week, now, context.ygdk));
                }
            }
        }
    }
    projection::remove_ambiguous_duplicates(&mut items, &mut BTreeMap::new());
    if items.len() > usize::from(u16::MAX) {
        return Err(CacheError::Capacity);
    }
    // 不受输入逐组到达顺序影响，同刻仍按既有来源、原响应顺序排列。
    items.sort_by_key(|v| match v.key.source.as_str() {
        "bykc" => 0,
        "spoc" => 1,
        "judge" => 2,
        "cgyy" => 3,
        "signin" => 4,
        "exam" => 5,
        _ => 6,
    });
    items.sort_by_key(|v| v.sort_time);
    if let Some(data) = data {
        merge_home_agenda_rows(items, &reopened, &data.overlays, &data.items, now)
    } else {
        merge_home_agenda_rows(items, &reopened, &BTreeMap::new(), &BTreeMap::new(), now)
    }
}

fn merge_home_agenda_rows(
    items: Vec<SchoolAgendaItem>,
    reopened: &BTreeSet<(String, String)>,
    overlays: &BTreeMap<String, SchoolAgendaOverlay>,
    local_items: &BTreeMap<Uuid, AgendaItem>,
    now: AgendaTime,
) -> CacheResult<Vec<AgendaEntry>> {
    let mut rows = Vec::new();
    for mut item in items {
        let key = super::operations::overlay_key(&item.key)?;
        let overlay = overlays.get(&key).filter(|o| o.deleted_at.is_none());
        if overlay.is_some_and(|o| o.hidden) {
            continue;
        }
        let explicit = overlay.filter(|o| o.completion_override);
        let pending = explicit.is_some_and(|o| o.completed_at.is_none());
        if explicit.is_some_and(|o| o.completed_at.is_some()) {
            continue;
        }
        if !(item.home_todo
            || pending
                && reopened.contains(&(item.key.source.clone(), item.key.upstream_id.clone())))
        {
            continue;
        }
        if pending && item.upstream_status.completed() {
            item.status_label = "本地待办".into();
        }
        rows.push(AgendaEntry {
            completed: false,
            hidden: false,
            note: overlay.and_then(|o| o.note.clone()),
            item: AgendaEntryItem::School(item),
        });
    }
    project_local_items(local_items.values(), now, &mut rows)?;
    if rows.len() > usize::from(u16::MAX) {
        return Err(CacheError::Capacity);
    }
    rows.sort_by_key(|row| (row.sort_time().is_none(), row.sort_time()));
    Ok(rows)
}

fn project_local_items<'a>(
    items: impl Iterator<Item = &'a AgendaItem>,
    now: AgendaTime,
    rows: &mut Vec<AgendaEntry>,
) -> CacheResult<()> {
    let today = now.datetime.date_naive();
    let near_end = today
        .checked_add_signed(Duration::days(8))
        .ok_or(CacheError::InvalidInput)?;
    let far_end = today
        .checked_add_signed(Duration::days(366))
        .ok_or(CacheError::InvalidInput)?;
    let push = |rows: &mut Vec<AgendaEntry>, occ: AgendaOccurrence| {
        rows.push(AgendaEntry {
            completed: false,
            hidden: false,
            note: occ.content.notes.clone(),
            item: AgendaEntryItem::Local(occ),
        });
    };
    let task_open = |occ: &AgendaOccurrence| {
        occ.completed_at.is_none() && occ.content.due.is_none_or(|due| due > now)
    };
    for item in items {
        if item.deleted_at.is_some() {
            continue;
        }
        match item.content.kind {
            AgendaKind::Event => {
                for occ in expand_agenda(item, today, near_end)? {
                    if occ.completed_at.is_none() {
                        push(rows, occ);
                    }
                }
            }
            AgendaKind::Task if item.rrule.is_none() => {
                let effective_due = item
                    .content
                    .due
                    .and_then(|d| item.overrides.get(&d.recurrence_id()).map(|o| o.due))
                    .unwrap_or(item.content.due);
                let day = effective_due.map_or(today, |d| d.datetime.date_naive());
                let next_day = day
                    .checked_add_signed(Duration::days(1))
                    .ok_or(CacheError::InvalidInput)?;
                for occ in expand_agenda(item, day, next_day)? {
                    if task_open(&occ) {
                        push(rows, occ);
                    }
                }
            }
            AgendaKind::Task => {
                let near: Vec<_> = expand_agenda(item, today, near_end)?
                    .into_iter()
                    .filter(task_open)
                    .collect();
                if !near.is_empty() {
                    for occ in near {
                        push(rows, occ);
                    }
                } else if let Some(first) = expand_agenda(item, near_end, far_end)?
                    .into_iter()
                    .find(task_open)
                {
                    push(rows, first);
                }
            }
        }
        if rows.len() > usize::from(u16::MAX) {
            return Err(CacheError::Capacity);
        }
    }
    Ok(())
}

fn signin(
    course: &CachedSigninClass,
    date: NaiveDate,
    now: AgendaTime,
    fresh: bool,
) -> Option<SchoolAgendaItem> {
    let mut item = school::signin(course, date, now)?;
    if fresh {
        item.home_todo = matches!(course.sign_status, Some(0 | 1))
            && school::signin_in_window(&item.timing, now);
        item.status_label = if course.sign_status == Some(1) {
            "已签到"
        } else {
            "未签到"
        }
        .into();
    }
    Some(item)
}

fn current_week(week: Option<&Week>, now: AgendaTime) -> Option<Week> {
    let week = week?;
    let weeks = CachedSemesterSchedule::normalized_weeks(&week.term, vec![week.clone()]).ok()?;
    weeks.into_iter().find(|w| {
        projection::parse_date(&w.start_date).is_some_and(|d| d <= now.datetime.date_naive())
            && projection::parse_date(&w.end_date).is_some_and(|d| now.datetime.date_naive() <= d)
    })
}
