//! 模型给出查询条件。本机只对照已查询的事实，不从用户句子推断日期、业务或动作。
use super::Stop;
use crate::task::{AgendaKind, CalendarKind, Declaration, Proposal, ReadQuery, SchoolKind};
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
    NaiveTime::parse_from_str(value, "%H:%M")
        .or_else(|_| NaiveTime::parse_from_str(value, "%H:%M:%S"))
        .map_err(|_| Stop::Incomplete)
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
    pub then_kind: Option<AgendaKind>,
    pub then_title: Option<String>,
    pub anchor: Option<Anchor>,
    pub offset_minutes: Option<i32>,
    pub offset_days: Option<i32>,
    pub due_time: Option<String>,
}

#[derive(Clone, Debug, Default)]
pub(in crate::task) struct Plan {
    pub queries: Vec<(ReadQuery, Filter)>,
    pub deliver: bool,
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
    pub automatic: bool,
    pub selected: Option<SchoolKind>,
    pub agenda: Option<Proposal>,
    pub requires_confirmation: bool,
}
impl Scope {
    pub fn uses_slot(&self) -> bool {
        self.selected.is_none()
            && matches!(self.plan.action.anchor, Some(Anchor::Start | Anchor::End))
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

/// 免确认只覆盖能逐项核实的单本续借。其他说法仍走同一工具和确认卡。
pub(super) fn automatic_renewal(text: &str, plan: &Plan, ceiling: Option<Declaration>) -> bool {
    let Some(terms) = plan.loans() else {
        return false;
    };
    if ceiling.and_then(|v| v.school) != Some(SchoolKind::Renew)
        || plan.venues()
        || plan.action.then_kind.is_some()
        || plan.action.pick == Pick::Suggest
        || !terms.exclude.is_empty()
        || terms.minimum_renewals.unwrap_or(1) != 1
        || terms.before_date.is_some()
    {
        return false;
    }
    // 免确认许可只认一条完整、独立的指令。普通确认路径不解读原句。
    let direct = |clause: &str| {
        let clause = clause.strip_prefix('请').unwrap_or(clause);
        let command = clause
            .strip_prefix("帮我")
            .or_else(|| clause.strip_prefix("给我"))
            .unwrap_or(clause);
        command
            .strip_prefix("续借")
            .is_some_and(|object| match terms.only.as_deref() {
                Some(title) => {
                    object == title
                        || object.strip_prefix('《').and_then(|s| s.strip_suffix('》'))
                            == Some(title)
                }
                None => object.is_empty() || object == "这一本",
            })
    };
    let mut clauses = text
        .split(['。', '！', '，', ',', ';', '；', '\n'])
        .map(str::trim)
        .filter(|v| !v.is_empty());
    let Some(first) = clauses.next() else {
        return false;
    };
    if terms.before_next.is_none() {
        return terms.only.is_some() && direct(first) && clauses.next().is_none();
    }
    if terms.before_next != Some(CalendarKind::Exams) || terms.only.is_some() {
        return false;
    }
    // 期限和唯一性都是硬条件。表示例外、改口或增加限制的句子不属于这份许可。
    let first = first.strip_prefix('请').unwrap_or(first);
    let range = first
        .strip_prefix("看看")
        .or_else(|| first.strip_prefix("查一下"))
        .or_else(|| first.strip_prefix('查'))
        .unwrap_or(first);
    let Some(due) = range.strip_prefix("下一场考试前") else {
        return false;
    };
    if !matches!(due, "哪些书会到期" | "到期的书" | "到期的借阅") {
        return false;
    }
    let mut clauses = clauses.peekable();
    if matches!(
        clauses.peek(),
        Some(&"只考虑还有续借次数的书" | &"只考虑可续借的书")
    ) {
        clauses.next();
    }
    let Some((quantity, command)) = clauses.next().and_then(|s| s.split_once('就')) else {
        return false;
    };
    matches!(quantity, "正好一本" | "只有一本" | "只剩一本" | "恰好一本")
        && direct(command)
        && clauses.all(|s| matches!(s, "多本让我选" | "多本先问我" | "其他别动"))
}
