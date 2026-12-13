//! 显式投影本机枚举，不依赖 Rust 与 Dart 的枚举顺序。
use super::types::{
    BridgeTaskAccess, BridgeTaskCategory, BridgeTaskCoverage, BridgeTaskError, BridgeTaskFinding,
    BridgeTaskFinished, BridgeTaskLocalStatus, BridgeTaskMatch, BridgeTaskPhase, BridgeTaskRead,
    BridgeTaskReadKind, BridgeTaskRecord, BridgeTaskRow, BridgeTaskStop, BridgeTaskSummary,
    BridgeTaskTicket, BridgeTaskUsage,
};
use crate::api::{agenda::models::BridgeAgendaTime, ai::BridgeAiError};
use chrono::{NaiveDateTime, Utc};
use ubaa_ai::task::{
    CalendarKind, Coverage, ReadQuery, ReadRequest, Row, TaskError, TaskUsage,
    local::{Catalog, Record, Status},
    policy::{Access, Finding, ReadSummary, Stop},
    session::{Category, Phase, TaskAccess, Ticket},
};
use ubaa_core::facade::{AgendaTime, ConnectionMode};

macro_rules! project {
    ($from:ident => $to:ident: $($variant:ident),+ $(,)?) => {
        impl From<$from> for $to {
            fn from(value: $from) -> Self {
                match value { $($from::$variant => Self::$variant,)+ }
            }
        }
    };
}
project!(Status => BridgeTaskLocalStatus: Shown, Applied, Declined, Cancelled, Skipped, Handoff, Partial, Failed, Unknown);
project!(BridgeTaskLocalStatus => Status: Shown, Applied, Declined, Cancelled, Skipped, Handoff, Partial, Failed, Unknown);
project!(Category => BridgeTaskCategory: Classrooms, Calendar, Agenda, Loans, Venues, Assignments, Boya, Grades, Profile, CardBalance, UnreadMail, Network, Ihome, Exercise, Notices, Finance, Health, Files);
project!(BridgeTaskCategory => Category: Classrooms, Calendar, Agenda, Loans, Venues, Assignments, Boya, Grades, Profile, CardBalance, UnreadMail, Network, Ihome, Exercise, Notices, Finance, Health, Files);
project!(Phase => BridgeTaskPhase: Running, User, Authentication, Host, Executing, Checking, Finished);
project!(Coverage => BridgeTaskCoverage: Complete, Partial, Stale, Failed, Unsupported);
project!(BridgeTaskCoverage => Coverage: Complete, Partial, Stale, Failed, Unsupported);
project!(CalendarKind => BridgeTaskReadKind: Exams, Schedule, Busy, Free);
project!(Finding => BridgeTaskFinding: Eligible, SameDay, Later, Ineligible, Unknown, Excluded,
    Unavailable, Restricted, OutsideWindow, Conflict);
project!(Stop => BridgeTaskStop: Denied, Unrelated, Incomplete, Unsupported, Ineligible, Changed,
    Conflict, NoMatch, Duplicate, Rejected, Pending, Cancelled, Unknown, Failed, Finished);

impl From<Ticket> for BridgeTaskTicket {
    fn from(value: Ticket) -> Self {
        Self {
            task: value.task,
            serial: value.serial,
        }
    }
}
impl From<BridgeTaskTicket> for Ticket {
    fn from(value: BridgeTaskTicket) -> Self {
        Self {
            task: value.task,
            serial: value.serial,
        }
    }
}
impl BridgeTaskAccess {
    pub(super) fn current(self, read_only: bool) -> TaskAccess {
        TaskAccess {
            account: self.account,
            generation: self.generation,
            service: self.service,
            access: Access {
                catalog: Catalog {
                    guide: self.guide,
                    controls: self.guide && !read_only,
                    memory: self.memory && !read_only,
                    planning: self.agenda,
                    school: !read_only && self.school,
                    agenda: !read_only && self.agenda,
                    records: self.records,
                    business: !read_only && self.school,
                    files: !read_only && self.school && self.files,
                },
                binding: self.binding,
                // 借阅只允许 Direct。真正的来源证据在本次读取结果中。
                route: ConnectionMode::Direct,
                enabled: self.enabled,
                automatic: !read_only && self.school && self.automatic,
            },
            categories: self.categories.into_iter().map(Into::into).collect(),
        }
    }
}

pub(super) fn now() -> NaiveDateTime {
    AgendaTime::new(Utc::now().fixed_offset())
        .datetime
        .naive_local()
}

pub(super) fn time(value: NaiveDateTime) -> BridgeAgendaTime {
    BridgeAgendaTime {
        rfc3339: value.format("%Y-%m-%dT%H:%M:%S+08:00").to_string(),
        timezone: "Asia/Shanghai".into(),
    }
}

impl From<&ReadRequest> for BridgeTaskRead {
    fn from(value: &ReadRequest) -> Self {
        let (kind, date, campus) = match &value.query {
            ReadQuery::Calendar { kind, date } => ((*kind).into(), *date, None),
            ReadQuery::Loans => (BridgeTaskReadKind::Loans, None, None),
            ReadQuery::Venues { date, campus } => {
                (BridgeTaskReadKind::Venues, Some(*date), campus.clone())
            }
        };
        Self {
            id: value.id,
            kind,
            date: date.map(|d| d.to_string()),
            campus,
        }
    }
}
impl From<Row> for BridgeTaskRow {
    fn from(row: Row) -> Self {
        match row {
            Row::Calendar {
                name,
                date,
                start,
                end,
                not_arranged,
            } => Self {
                title: name,
                date: date.map(|d| d.to_string()),
                start: start.map(time),
                end: end.map(time),
                not_arranged,
                ..Self::default()
            },
            Row::Loan {
                reference,
                title,
                due_date,
                can_renew_times,
            } => Self {
                reference: Some(reference),
                title,
                date: due_date.map(|d| d.to_string()),
                remaining: can_renew_times,
                ..Self::default()
            },
            Row::Venue {
                reference,
                levels,
                start,
                end,
                available,
                restriction,
            } => Self {
                reference: Some(reference),
                title: levels.join(" · "),
                start: Some(time(start)),
                end: Some(time(end)),
                available: Some(available),
                restriction,
                ..Self::default()
            },
        }
    }
}
impl From<ReadSummary> for BridgeTaskSummary {
    fn from(value: ReadSummary) -> Self {
        let matches = |rows: Vec<(String, Finding)>| {
            rows.into_iter()
                .map(|(reference, finding)| BridgeTaskMatch {
                    reference,
                    finding: finding.into(),
                })
                .collect()
        };
        Self {
            next_exam: value.next_exam.map(|(d, _)| d.to_string()),
            next_exam_start: value.next_exam.and_then(|(_, t)| t.map(time)),
            boundary: value.boundary.map(|d| d.to_string()),
            loans: matches(value.loans),
            venues: matches(value.venues),
        }
    }
}
impl From<TaskUsage> for BridgeTaskUsage {
    fn from(usage: TaskUsage) -> Self {
        Self {
            requests: u32::try_from(usage.requests).expect("任务有请求上限"),
            tools: u32::try_from(usage.tools).expect("任务有工具上限"),
            input_tokens: usage.input_tokens,
            output_tokens: usage.output_tokens,
        }
    }
}
impl From<TaskError> for BridgeTaskFinished {
    fn from(error: TaskError) -> Self {
        use BridgeTaskError as E;
        let (error, failure) = match error {
            TaskError::Model(e) => (E::Model, Some(BridgeAiError::from(e).failure)),
            TaskError::Budget => (E::Budget, None),
            TaskError::InvalidCall => (E::InvalidCall, None),
            TaskError::RepeatedCall => (E::RepeatedCall, None),
            TaskError::InvalidReply => (E::InvalidReply, None),
            TaskError::Waiting => (E::Waiting, None),
            TaskError::Finished => (E::Finished, None),
        };
        Self {
            stop: None,
            error: Some(error),
            failure,
            message: None,
            local_status: None,
            history_saved: None,
        }
    }
}

impl From<&Record> for BridgeTaskRecord {
    fn from(query: &Record) -> Self {
        Self {
            topic: query.topic.into(),
            page: query.page,
            filter: query.filter.clone(),
            extra: query.extra.clone(),
            term: query.term.clone(),
            all_terms: query.all_terms,
            day: query.day.map(|d| d.to_string()),
            period: query.period.clone(),
            row: query.row,
            card: query.card,
        }
    }
}
