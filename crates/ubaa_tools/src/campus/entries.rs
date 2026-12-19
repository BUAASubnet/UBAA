use chrono::NaiveDate;
use ubaa_core::facade::{
    AgendaEntry, AgendaEntryItem, AgendaKind, AgendaTiming, JudgeSubmissionStatus,
    SchoolAgendaStatus, SpocSubmissionStatus,
};

use super::intervals::{Span, Time, midnight};
use super::{
    CampusQuery, CampusTask, Coverage, Item, QueryError, Source, SourceStatus, UiItem, When,
};

pub(super) struct Row<'a> {
    pub entry: &'a AgendaEntry,
    source: Source,
    title: &'a str,
    location: Option<&'a str>,
    timing: Timing,
}

enum Timing {
    Period(Span),
    StartOnly(Time),
    EndOnly(Time),
    AllDay(Span),
    Deadline(Time),
    DateOnly(NaiveDate),
}

impl Row<'_> {
    pub fn span(&self) -> Option<Span> {
        match self.timing {
            Timing::Period(span) | Timing::AllDay(span) => Some(span),
            Timing::Deadline(_)
            | Timing::DateOnly(_)
            | Timing::StartOnly(_)
            | Timing::EndOnly(_) => None,
        }
    }

    pub fn ui(&self, index: usize) -> UiItem {
        UiItem {
            id: id(index),
            source: self.source,
            title: self.title.to_owned(),
            location: self.location.map(str::to_owned),
            timing: self.when(),
        }
    }

    fn when(&self) -> When {
        match self.timing {
            Timing::StartOnly(start) => When::PartialPeriod {
                start: Some(start.to_rfc3339()),
                end: None,
            },
            Timing::EndOnly(end) => When::PartialPeriod {
                start: None,
                end: Some(end.to_rfc3339()),
            },
            Timing::Period(span) => When::Period {
                start: span.start.to_rfc3339(),
                end: span.end.to_rfc3339(),
            },
            Timing::AllDay(span) => When::AllDay {
                from: span.start.date_naive().to_string(),
                to: span.end.date_naive().to_string(),
            },
            Timing::Deadline(due) => When::Deadline {
                due: due.to_rfc3339(),
            },
            Timing::DateOnly(date) => When::DateOnly {
                date: date.to_string(),
            },
        }
    }

    pub fn item(&self, index: usize, request: &CampusQuery) -> Item {
        Item {
            id: id(index),
            source: self.source,
            title: (request.include_titles
                && !matches!(self.source, Source::Personal | Source::Cgyy)
                && !self.title.trim().is_empty())
            .then(|| self.title.to_owned()),
            location: self
                .location
                .filter(|_| request.include_locations)
                .map(str::to_owned),
            timing: self.when(),
        }
    }
}

pub(super) fn id(index: usize) -> String {
    format!("e{index}")
}

fn source(entry: &AgendaEntry) -> Option<Source> {
    match &entry.item {
        AgendaEntryItem::Local(_) => Some(Source::Personal),
        AgendaEntryItem::School(school) => match school.upstream_status {
            SchoolAgendaStatus::Schedule { .. } => Some(Source::Schedule),
            SchoolAgendaStatus::Exam { .. } => Some(Source::Exam),
            SchoolAgendaStatus::Judge { .. } => Some(Source::Judge),
            SchoolAgendaStatus::Spoc { .. } => Some(Source::Spoc),
            // 日程保留历史预约；Core 的首页投影排除了已取消、审核驳回和已结束的订单。
            SchoolAgendaStatus::Cgyy { .. } => school.home_todo.then_some(Source::Cgyy),
            SchoolAgendaStatus::Bykc { .. }
            | SchoolAgendaStatus::Signin { .. }
            | SchoolAgendaStatus::Ygdk { .. } => None,
        },
    }
}

fn incomplete(status: &mut SourceStatus) {
    if status.state == Coverage::Complete {
        status.state = Coverage::Partial;
    }
}

fn pending(entry: &AgendaEntry, status: &mut SourceStatus) -> bool {
    let AgendaEntryItem::School(school) = &entry.item else {
        return false;
    };
    match school.upstream_status {
        SchoolAgendaStatus::Spoc {
            status: SpocSubmissionStatus::Unsubmitted,
            ..
        }
        | SchoolAgendaStatus::Judge {
            status: JudgeSubmissionStatus::Unsubmitted | JudgeSubmissionStatus::Partial,
            ..
        } => true,
        SchoolAgendaStatus::Spoc {
            status: SpocSubmissionStatus::Unknown,
            ..
        }
        | SchoolAgendaStatus::Judge {
            status: JudgeSubmissionStatus::Unknown,
            ..
        } => {
            incomplete(status);
            false
        }
        SchoolAgendaStatus::Spoc {
            status: SpocSubmissionStatus::Submitted,
            ..
        }
        | SchoolAgendaStatus::Judge {
            status: JudgeSubmissionStatus::Submitted,
            ..
        }
        | SchoolAgendaStatus::Schedule { .. }
        | SchoolAgendaStatus::Exam { .. }
        | SchoolAgendaStatus::Bykc { .. }
        | SchoolAgendaStatus::Cgyy { .. }
        | SchoolAgendaStatus::Signin { .. }
        | SchoolAgendaStatus::Ygdk { .. } => false,
    }
}

fn timing(
    entry: &AgendaEntry,
    bounds: Span,
    status: &mut SourceStatus,
) -> Result<Option<Timing>, QueryError> {
    let result = match entry.timing() {
        AgendaTiming::Deadline(due) => bounds
            .contains(due.datetime)
            .then_some(Timing::Deadline(due.datetime)),
        AgendaTiming::Period {
            start: Some(a),
            end: Some(b),
        } if a.datetime < b.datetime => Span::new(a.datetime, b.datetime)
            .intersection(bounds)
            .map(Timing::Period),
        AgendaTiming::Period { start, end } => {
            incomplete(status);
            start
                .or(end)
                .filter(|t| bounds.contains(t.datetime))
                .map(|t| match (start, end) {
                    (Some(_), None) => Timing::StartOnly(t.datetime),
                    (None, Some(_)) => Timing::EndOnly(t.datetime),
                    _ => Timing::DateOnly(t.datetime.date_naive()),
                })
        }
        AgendaTiming::AllDay { from, to } => {
            let days = Span::new(midnight(from)?, midnight(to)?);
            days.intersection(bounds).map(|span| {
                if status.source == Source::Personal {
                    Timing::AllDay(span)
                } else {
                    // 学校全天占位只证明日期，不能把它当作占满一天或全天空闲。
                    incomplete(status);
                    Timing::DateOnly(span.start.date_naive())
                }
            })
        }
        AgendaTiming::Undated => {
            if status.source != Source::Personal {
                incomplete(status);
            }
            None
        }
    };
    Ok(result)
}

pub(super) fn collect<'a>(
    entries: &'a [AgendaEntry],
    task: CampusTask,
    bounds: Span,
    sources: &mut [SourceStatus],
) -> Result<Vec<Row<'a>>, QueryError> {
    let occupancy = matches!(task, CampusTask::Study { .. } | CampusTask::Conflicts);
    let mut rows = Vec::new();
    for entry in entries {
        if entry.hidden || (entry.completed && (occupancy || task == CampusTask::Assignments)) {
            continue;
        }
        let Some(source) = source(entry) else {
            continue;
        };
        let Some(status) = sources.iter_mut().find(|s| s.source == source) else {
            continue;
        };
        if occupancy
            && matches!(&entry.item, AgendaEntryItem::Local(v) if v.content.kind == AgendaKind::Task)
        {
            continue;
        }
        let Some(timing) = timing(entry, bounds, status)? else {
            continue;
        };
        if task == CampusTask::Assignments
            && (!matches!(timing, Timing::Deadline(_)) || !pending(entry, status))
        {
            continue;
        }
        let location = match &entry.item {
            AgendaEntryItem::School(item) if matches!(source, Source::Schedule | Source::Exam) => {
                item.location
                    .as_deref()
                    .map(str::trim)
                    .filter(|v| !v.is_empty())
            }
            AgendaEntryItem::School(_) | AgendaEntryItem::Local(_) => None,
        };
        rows.push(Row {
            entry,
            source,
            title: if source == Source::Cgyy {
                "研讨室预约"
            } else {
                entry.title()
            },
            location,
            timing,
        });
    }
    rows.sort_by_key(|r| match r.timing {
        Timing::Period(span) | Timing::AllDay(span) => span.start.naive_local(),
        Timing::Deadline(t) | Timing::StartOnly(t) | Timing::EndOnly(t) => t.naive_local(),
        Timing::DateOnly(date) => date.and_time(chrono::NaiveTime::MIN),
    });
    Ok(rows)
}
