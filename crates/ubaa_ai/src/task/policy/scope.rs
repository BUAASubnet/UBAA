//! 模型给出查询条件。本机只对照已查询的事实，不从用户句子推断日期、业务或动作。
use super::Stop;
use crate::task::{CalendarKind, Proposal, ReadQuery, SchoolKind};
use chrono::{Duration, NaiveDate, NaiveDateTime, NaiveTime};
use serde::Deserialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(in crate::task) enum Boundary {
    Date(NaiveDate),
    Next(CalendarKind),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(in crate::task) enum Anchor {
    Start,
    End,
    NextExam,
    NextClass,
    Due,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
pub(in crate::task) enum Pick {
    #[default]
    Ask,
    Suggest,
    Unique,
}

/// 每个查询独立携带条件，跨批次继续提问不能冲掉已绑定的筛选条件。
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(in crate::task) struct Filter {
    pub only: Option<String>,
    pub exclude: Vec<String>,
    pub minimum_renewals: Option<u32>,
    pub before_date: Option<NaiveDate>,
    pub before_next: Option<CalendarKind>,
    pub from: Option<String>,
    pub until: Option<String>,
    pub exact_start: bool,
    pub min_minutes: Option<u16>,
    pub minutes: Option<u16>,
    pub avoid: Option<CalendarKind>,
}

impl Filter {
    pub fn boundary(&self) -> Option<Boundary> {
        self.before_date
            .map(Boundary::Date)
            .or_else(|| self.before_next.map(Boundary::Next))
    }

    pub fn matches(&self, name: &str, levels: &[String]) -> Result<bool, Stop> {
        let hit = |term: &str| {
            name.trim() == term.trim() || levels.iter().any(|part| part.trim() == term.trim())
        };
        if name.trim().is_empty() && (self.only.is_some() || !self.exclude.is_empty()) {
            return Err(Stop::Incomplete);
        }
        Ok(self.only.as_deref().is_none_or(hit) && !self.exclude.iter().any(|s| hit(s)))
    }

    pub fn window(&self, date: NaiveDate) -> Result<Window, Stop> {
        let start = date.and_time(
            self.from
                .as_deref()
                .map(clock)
                .transpose()?
                .unwrap_or_default(),
        );
        let end = match self.until.as_deref() {
            None | Some("24:00") => date
                .succ_opt()
                .ok_or(Stop::Incomplete)?
                .and_time(NaiveTime::MIN),
            Some(until) => date.and_time(clock(until)?),
        };
        if start >= end
            || self.exact_start && self.from.is_none()
            || self.minutes.is_some() && self.min_minutes.is_some()
            || self.minutes.or(self.min_minutes) == Some(0)
        {
            return Err(Stop::Conflict);
        }
        Ok(Window {
            start,
            end,
            exact_start: self.exact_start,
            minimum: Duration::minutes(i64::from(
                self.minutes.or(self.min_minutes).unwrap_or_default(),
            )),
            exact_length: self.minutes.is_some(),
        })
    }
}

pub(in crate::task) fn clock(value: &str) -> Result<NaiveTime, Stop> {
    const DT_FORMATS: &[&str] = &[
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%dT%H:%M",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%d %H:%M",
    ];
    let trimmed = value.trim();
    if let Ok(t) = NaiveTime::parse_from_str(trimmed, "%H:%M")
        .or_else(|_| NaiveTime::parse_from_str(trimmed, "%H:%M:%S"))
    {
        return Ok(t);
    }
    DT_FORMATS
        .iter()
        .find_map(|fmt| NaiveDateTime::parse_from_str(trimmed, fmt).ok())
        .map(|dt| dt.time())
        .ok_or(Stop::Incomplete)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(in crate::task) struct Window {
    pub start: NaiveDateTime,
    pub end: NaiveDateTime,
    exact_start: bool,
    minimum: Duration,
    exact_length: bool,
}
impl Window {
    pub fn includes(self, start: NaiveDateTime, end: NaiveDateTime) -> bool {
        start >= self.start
            && (!self.exact_start || start == self.start)
            && end <= self.end
            && start < end
            && end - start >= self.minimum
            && (!self.exact_length || end - start == self.minimum)
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub(in crate::task) struct ActionTerms {
    pub pick: Pick,
    pub anchor: Option<Anchor>,
    pub offset_minutes: Option<i32>,
    pub offset_days: Option<i32>,
    pub due_time: Option<String>,
}

#[derive(Clone, Debug, Default)]
pub(in crate::task) struct Plan {
    pub queries: Vec<(ReadQuery, Filter)>,
    pub action: ActionTerms,
}

pub(super) fn calendar_source(kind: CalendarKind) -> CalendarKind {
    if kind == CalendarKind::Free {
        CalendarKind::Busy
    } else {
        kind
    }
}

impl Plan {
    pub fn upsert_query(&mut self, query: ReadQuery, filter: Filter) {
        if let Some((_, existing)) = self.queries.iter_mut().find(|(q, _)| *q == query) {
            *existing = filter;
        } else {
            self.queries.push((query, filter));
        }
    }
    pub fn filter(&self, query: &ReadQuery) -> Result<&Filter, Stop> {
        self.queries
            .iter()
            .find(|(q, _)| q == query)
            .map(|(_, f)| f)
            .ok_or(Stop::Incomplete)
    }
    pub fn loans(&self) -> Option<&Filter> {
        self.filter(&ReadQuery::Loans).ok()
    }
    pub fn venues(&self) -> bool {
        self.queries
            .iter()
            .any(|(q, _)| matches!(q, ReadQuery::Venues { .. }))
    }
    pub fn has(&self, source: CalendarKind) -> bool {
        self.queries.iter().any(
            |(q, _)| matches!(q,ReadQuery::Calendar{kind,..} if calendar_source(*kind)==source),
        )
    }
    pub fn conflict_sources(&self, day: NaiveDate) -> impl Iterator<Item = CalendarKind> + '_ {
        [CalendarKind::Busy, CalendarKind::Schedule]
            .into_iter()
            .filter(move |kind| {
                self.queries.iter().any(|(q, filter)| match q {
                    ReadQuery::Calendar {
                        kind: source,
                        date: Some(date),
                    } => {
                        *date == day
                            && calendar_source(*source) == *kind
                            && (*kind == CalendarKind::Busy || self.venues())
                    }
                    ReadQuery::Venues { date, .. } => {
                        *date == day && filter.avoid.map(calendar_source) == Some(*kind)
                    }
                    ReadQuery::Loans | ReadQuery::Calendar { date: None, .. } => false,
                })
            })
    }
    pub fn single_domain(&self) -> Option<SchoolKind> {
        match (self.loans().is_some(), self.venues()) {
            (true, false) => Some(SchoolKind::Renew),
            (false, true) => Some(SchoolKind::Reserve),
            _ => None,
        }
    }
    pub fn covered(&self) -> bool {
        self.queries.iter().all(|(q,f)| {
            if f.before_next.is_some_and(|k| !self.has(k)) {return false;}
            if let ReadQuery::Venues{date,..}=q && let Some(avoid)=f.avoid {
                return self.queries.iter().any(|(query,_)|matches!(query, ReadQuery::Calendar{kind,date:Some(day)} if day==date && calendar_source(*kind)==calendar_source(avoid)));
            }
            true
        })
    }
}

pub(super) struct Scope {
    pub now: NaiveDateTime,
    pub plan: Plan,
    pub selected: Option<SchoolKind>,
    pub agenda: Option<Proposal>,
}
impl Scope {
    pub fn uses_slot(&self) -> bool {
        !matches!(
            self.agenda,
            Some(Proposal::Agenda {
                source: Some(_),
                ..
            })
        ) && matches!(self.plan.action.anchor, Some(Anchor::Start | Anchor::End))
    }
    pub fn due_before(&self) -> Option<Boundary> {
        self.plan.loans().and_then(Filter::boundary)
    }
    pub fn relevant(query: &ReadQuery, kind: SchoolKind) -> bool {
        matches!(
            (query, kind),
            (ReadQuery::Loans, SchoolKind::Renew) | (ReadQuery::Venues { .. }, SchoolKind::Reserve)
        )
    }
}
