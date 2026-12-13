use super::{
    Preference, StudyOption, StudyRequest, StudyResult, StudyState,
    courses::{self, Task},
};
use crate::{
    CampusTool,
    agenda_tools::ToolError,
    campus::{Answer, CampusTask, Interval, Source},
    memory_tools::MemoryPlanner,
};
use chrono::{DateTime, Duration, FixedOffset, Timelike};
use rig_core::tool::ToolExecutionError;
use std::collections::BTreeSet;

pub(super) type Time = DateTime<FixedOffset>;
pub(super) fn parse(raw: &str) -> Result<Time, ToolExecutionError> {
    raw.parse()
        .map_err(|_| ToolExecutionError::other("复习时间不可用"))
}

pub(super) async fn suggest(
    campus: &CampusTool,
    request: &StudyRequest,
    memory: Option<&MemoryPlanner>,
) -> Result<(StudyResult, Vec<ubaa_core::facade::Week>), ToolExecutionError> {
    let mut query = request.query()?;
    let (snapshot, free) = campus.query(&query).await?;
    query.task = CampusTask::Conflicts;
    let conflicts = if let Answer::Conflicts { count } = snapshot.project(&query)?.model.answer {
        Some(count)
    } else {
        None
    };
    let mut result = StudyResult {
        state: StudyState::Incomplete,
        sources: free.model.sources,
        conflicts,
        exam_start: None,
        options: vec![],
        course_count: 0,
    };
    let Answer::Study { slots } = free.model.answer else {
        return Ok((result, snapshot.weeks.into_owned()));
    };
    let mut topics = courses::courses(&snapshot, request)?;
    if request.before_next_exam {
        let Some(exam) = topics.next_exam else {
            result.state = StudyState::NoExam;
            return Ok((result, snapshot.weeks.into_owned()));
        };
        result.exam_start = Some(exam.to_rfc3339());
    } else if request.subjects.is_empty() {
        result
            .sources
            .extend(courses::assignments(campus, request, &mut topics.tasks).await?);
    }
    let window = memory
        .map(|m| courses::personalize(&mut topics.tasks, m))
        .transpose()?
        .flatten()
        // 宽泛可用范围内仍遵循习惯；本轮主动忽略习惯或指定的时段确实与习惯冲突时例外。
        .filter(|&(start, end)| {
            let overlap = end.min(request.end_minute).saturating_sub(start.max(request.start_minute));
            request.ignore_habit != Some(true) && (!request.explicit_window || overlap >= request.minutes)
        });
    result.course_count = topics
        .tasks
        .iter()
        .filter(|task| task.course.is_some())
        .count();
    let cutoff = topics.next_exam.filter(|_| request.before_next_exam);
    result.options = choose(request, &slots, window, cutoff, &mut topics.tasks)?;
    let covered: BTreeSet<_> = result
        .options
        .iter()
        .filter_map(|s| s.course.as_deref())
        .collect();
    let missed = (request.all_courses || !request.subjects.is_empty())
        && (covered.is_empty() || covered.len() < result.course_count);
    result.state = match result.options.len() {
        0 => StudyState::NoFit,
        count if count < usize::from(request.sessions) || missed || topics.missing => {
            StudyState::Insufficient
        }
        _ => StudyState::Ready,
    };
    Ok((result, snapshot.weeks.into_owned()))
}

// 每日窗口和学校/个人占用由校园查询统一计算。跨午夜的空档需按北京时间分日。
fn gaps(
    slots: &[Interval],
    window: Option<(u16, u16)>,
) -> Result<Vec<(Time, Time)>, ToolExecutionError> {
    let (from, to) = window.unwrap_or((0, 1440));
    let mut gaps = Vec::new();
    for slot in slots {
        let mut start = parse(&slot.start)?;
        start += Duration::seconds(i64::from((60 - start.second()) % 60));
        let end = parse(&slot.end)?;
        let end = end - Duration::seconds(i64::from(end.second()));
        while start < end {
            let midnight = start - Duration::seconds(i64::from(start.num_seconds_from_midnight()));
            let a = start.max(midnight + Duration::minutes(i64::from(from)));
            let b = end.min(midnight + Duration::minutes(i64::from(to)));
            if a < b {
                gaps.push((a, b));
            }
            start = midnight + Duration::days(1);
        }
    }
    Ok(gaps)
}

/// 先覆盖各科和每份未完成作业，再循环安排复习。先排最早截止，不把第一场考试当作所有科目的截止。
fn choose(
    request: &StudyRequest,
    slots: &[Interval],
    window: Option<(u16, u16)>,
    cutoff: Option<Time>,
    tasks: &mut [Task],
) -> Result<Vec<StudyOption>, ToolExecutionError> {
    let mut gaps = gaps(slots, window)?;
    tasks.sort_by_key(|t| {
        (
            request.all_courses && t.course.is_none(),
            t.priority().is_none(),
            t.priority(),
            t.progress.is_none(),
            t.progress,
            !t.difficulty,
        )
    });
    let duration = Duration::minutes(i64::from(request.minutes));
    let mut used = BTreeSet::new();
    let mut booked = BTreeSet::new();
    let daily = request.daily_once == Some(true);
    let mut share_days = false;
    let mut options = Vec::new();
    loop {
        let count = options.len();
        for task in &*tasks {
            if count > 0 && task.course.is_none() {
                continue;
            }
            if options.len() >= usize::from(request.sessions) {
                break;
            }
            let candidate = gaps
                .iter()
                .enumerate()
                .filter_map(|(i, &(start, end))| {
                    let day = start.date_naive();
                    if (daily || count > 0 && !share_days) && used.contains(&day)
                        || task
                            .course
                            .as_deref()
                            .is_some_and(|name| booked.contains(&(day, name)))
                    {
                        return None;
                    }
                    let until = task.deadline.into_iter().chain(cutoff).fold(end, Time::min);
                    if until - start < duration {
                        return None;
                    }
                    let time = match request.preference {
                        Preference::Earlier => start,
                        Preference::Later => until - duration,
                    };
                    let order = if request.preference == Preference::Earlier {
                        time.timestamp()
                    } else {
                        -time.timestamp()
                    };
                    Some(((used.contains(&day), day, order), i, time))
                })
                .min();
            let Some((_, i, start)) = candidate else {
                continue;
            };
            let end = start + duration;
            let (left, right) = gaps.swap_remove(i);
            if start - left >= duration {
                gaps.push((left, start));
            }
            if right - end >= duration {
                gaps.push((end, right));
            }
            used.insert(start.date_naive());
            if let Some(name) = task.course.as_deref() {
                booked.insert((start.date_naive(), name));
            }
            options.push(StudyOption {
                number: 0,
                interval: Interval {
                    start: start.to_rfc3339(),
                    end: end.to_rfc3339(),
                },
                title: task.title.clone(),
                course: task.course.clone(),
                deadline: task.deadline.map(|t| t.to_rfc3339()),
                source: task.source,
            });
        }
        // 只有灵活排期可以在空白日期用尽后共享日期，同日仍不重复安排同一科。
        if !daily && options.len() == count && count > 0 && !share_days {
            share_days = true;
            continue;
        }
        if options.len() == count || options.len() >= usize::from(request.sessions) {
            break;
        }
    }
    options.sort_by(|a, b| a.interval.start.cmp(&b.interval.start));
    for (i, option) in options.iter_mut().enumerate() {
        option.number = i + 1;
    }
    Ok(options)
}

// 不重排已确认时段。每笔提交前只比对原目标、截止和空档，前一笔写入不影响后一笔的身份。
pub(super) async fn recheck(
    campus: &CampusTool,
    request: &StudyRequest,
    exam: Option<&str>,
    items: &[&StudyOption],
) -> Result<(), ToolError> {
    let query = request.query().map_err(|_| ToolError::Clarify)?;
    let (snapshot, free) = campus
        .query(&query)
        .await
        .map_err(|_| ToolError::Cancelled)?;
    let Answer::Study { slots } = free.model.answer else {
        return Err(ToolError::Clarify);
    };
    let mut current = courses::courses(&snapshot, request).map_err(|_| ToolError::Clarify)?;
    if request.before_next_exam && current.next_exam.map(|t| t.to_rfc3339()).as_deref() != exam {
        return Err(ToolError::Clarify);
    }
    if items
        .iter()
        .any(|s| matches!(s.source, Source::Spoc | Source::Judge))
    {
        courses::assignments(campus, request, &mut current.tasks)
            .await
            .map_err(|_| ToolError::Cancelled)?;
    }
    for item in items {
        let start = parse(&item.interval.start).map_err(|_| ToolError::Clarify)?;
        let end = parse(&item.interval.end).map_err(|_| ToolError::Clarify)?;
        if start <= chrono::Utc::now()
            || end - start != Duration::minutes(i64::from(request.minutes))
            || request.before_next_exam && current.next_exam.is_none_or(|exam| end > exam)
            || !current.tasks.iter().any(|t| t.matches(item))
            || !slots.iter().any(|slot| {
                parse(&slot.start).is_ok_and(|a| a <= start)
                    && parse(&slot.end).is_ok_and(|b| b >= end)
            })
        {
            return Err(ToolError::Clarify);
        }
    }
    Ok(())
}
