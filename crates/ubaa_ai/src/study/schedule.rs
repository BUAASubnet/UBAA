use super::{Preference, StudyOption, StudyRequest, StudyResult, StudyState};
use crate::{
    CampusTool,
    agenda_tools::ToolError,
    campus::{Answer, CampusQuery, CampusTask, Interval, When},
    tools::CampusSnapshot,
};
use chrono::{DateTime, Duration, FixedOffset, Timelike};
use rig_core::tool::ToolExecutionError;
use std::collections::BTreeMap;
use ubaa_core::facade::AgendaTime;

type Time = DateTime<FixedOffset>;
fn parse(raw: &str) -> Result<Time, ToolExecutionError> {
    raw.parse()
        .map_err(|_| ToolExecutionError::other("复习时间不可用"))
}

pub(super) async fn suggest(
    campus: &CampusTool,
    request: &StudyRequest,
) -> Result<(StudyResult, Vec<ubaa_core::facade::Week>), ToolExecutionError> {
    let mut query = request.query()?;
    let (snapshot, free) = campus.query(&query).await?;
    query.task = CampusTask::Conflicts;
    let conflicts = if let Answer::Conflicts { conflicts } = snapshot.project(&query)?.model.answer
    {
        Some(conflicts.len())
    } else {
        None
    };
    let mut result = StudyResult {
        state: StudyState::Incomplete,
        sources: free.model.sources,
        conflicts,
        exam_start: None,
        options: Vec::new(),
    };
    let Answer::Study { slots } = free.model.answer else {
        return Ok((result, snapshot.weeks.into_owned()));
    };
    let mut cutoff = None;
    if request.before_next_exam {
        cutoff = next_exam(&snapshot, query)?;
        let Some(time) = cutoff else {
            result.state = StudyState::NoExam;
            return Ok((result, snapshot.weeks.into_owned()));
        };
        result.exam_start = Some(time.to_rfc3339());
    }
    result.options = choose(request, &slots, cutoff)?;
    result.state = match result.options.len() {
        0 => StudyState::NoFit,
        count if count < usize::from(request.sessions) => StudyState::Insufficient,
        _ => StudyState::Ready,
    };
    Ok((result, snapshot.weeks.into_owned()))
}

// 原查询已扣除课程、考试和个人事项。全天窗口可能跨多个自然日，按北京时间拆开。
fn choose(
    request: &StudyRequest,
    slots: &[Interval],
    cutoff: Option<Time>,
) -> Result<Vec<StudyOption>, ToolExecutionError> {
    let duration = Duration::minutes(i64::from(request.minutes));
    let mut days = BTreeMap::new();
    for slot in slots {
        let mut start = parse(&slot.start)?;
        let end = parse(&slot.end)?;
        let end = cutoff.map_or(end, |t| t.min(end));
        start += Duration::seconds(i64::from((60 - start.second()) % 60));
        while start < end {
            let day = start.date_naive();
            let next =
                start + Duration::seconds(i64::from(86400 - start.num_seconds_from_midnight()));
            let until = next.min(end);
            let until = until - Duration::seconds(i64::from(until.second()));
            if until - start >= duration {
                match request.preference {
                    Preference::Earlier => {
                        days.entry(day).or_insert(start);
                    }
                    Preference::Later => {
                        days.insert(day, until - duration);
                    }
                }
            }
            start = next;
        }
    }
    Ok(days
        .into_values()
        .take(usize::from(request.sessions))
        .enumerate()
        .map(|(i, start)| StudyOption {
            number: i + 1,
            interval: Interval {
                start: start.to_rfc3339(),
                end: (start + duration).to_rfc3339(),
            },
        })
        .collect())
}

fn next_exam(
    snapshot: &CampusSnapshot<'_>,
    mut query: CampusQuery,
) -> Result<Option<Time>, ToolExecutionError> {
    query.task = CampusTask::Exams;
    let mut cutoff = None;
    if let Answer::Items { items } = snapshot.project(&query)?.model.answer {
        for exam in items {
            let When::Period { start, .. } = exam.timing else {
                return Err(ToolExecutionError::other("考试时间不完整"));
            };
            let start = parse(&start)?;
            if start > snapshot.scope.now.datetime && cutoff.is_none_or(|old| start < old) {
                cutoff = Some(start);
            }
        }
    }
    Ok(cutoff)
}

// 等待逐项确认时，原空档可能已过或被占用。只核对当前项，不重排已成功的其他项。
pub(super) async fn recheck(
    campus: &CampusTool,
    request: &StudyRequest,
    exam: Option<&str>,
    start: AgendaTime,
    end: AgendaTime,
) -> Result<(), ToolError> {
    let query = request.query().map_err(|_| ToolError::Clarify)?;
    let (snapshot, free) = campus
        .query(&query)
        .await
        .map_err(|_| ToolError::Cancelled)?;
    if let Some(expected) = exam
        && next_exam(&snapshot, query)
            .map_err(|_| ToolError::Clarify)?
            .map(|t| t.to_rfc3339())
            .as_deref()
            != Some(expected)
    {
        return Err(ToolError::Clarify);
    }
    if let Answer::Study { slots } = free.model.answer
        && start.datetime > chrono::Utc::now()
        && slots.iter().any(|slot| {
            parse(&slot.start).is_ok_and(|t| t <= start.datetime)
                && parse(&slot.end).is_ok_and(|t| t >= end.datetime)
        })
    {
        return Ok(());
    }
    Err(ToolError::Clarify)
}
