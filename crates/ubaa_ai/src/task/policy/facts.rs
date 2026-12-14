//! 只用宿主交回的结构化事实。查询返回顺序与学校列表顺序都不能决定办理对象。
mod slots;
use super::{Policy, Scope, Stop, scope::Boundary};
use crate::task::{CalendarKind, Coverage, ReadQuery, ReadReply, ReadRequest, Row, SchoolKind};
use chrono::{NaiveDate, NaiveDateTime};
use serde::Serialize;
use std::collections::{BTreeMap, BTreeSet};

/// 初读筛选结果。合格仅表示当前行符合条件，提交仍需完整覆盖与正式资格。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Finding {
    Eligible,
    SameDay,
    Later,
    Ineligible,
    Unknown,
    Excluded,
    Unavailable,
    Restricted,
    OutsideWindow,
    Conflict,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize)]
pub struct ReadSummary {
    pub next_exam: Option<(NaiveDate, Option<NaiveDateTime>)>,
    pub boundary: Option<NaiveDate>,
    pub loans: Vec<(String, Finding)>,
    pub venues: Vec<(String, Finding)>,
}

impl Policy {
    /// 按初读顺序交付，覆盖状态和原始行由宿主保留。不能从回答文字推断候选。
    #[must_use]
    pub fn summary(&self) -> ReadSummary {
        let facts = &self.facts;
        let scope = &self.scope;
        let before = facts.boundary(scope);
        let mut summary = ReadSummary {
            next_exam: facts.next(CalendarKind::Exams, scope.now).ok(),
            boundary: before.ok().flatten(),
            ..ReadSummary::default()
        };
        for (request, reply) in &facts.0 {
            for row in &reply.rows {
                let (reference, items) = match row {
                    Row::Loan { reference, .. } => (reference, &mut summary.loans),
                    Row::Venue { reference, .. } => (reference, &mut summary.venues),
                    Row::Calendar { .. } => continue,
                };
                let result = facts.classify(scope, &request.query, row, before, true);
                items.push((reference.clone(), result.unwrap_or(Finding::Unknown)));
            }
        }
        summary
    }
}

#[derive(Default)]
pub(super) struct Facts(Vec<(ReadRequest, ReadReply)>);

pub(super) type Candidates<'a> = BTreeMap<&'a str, &'a Row>;

impl Facts {
    pub fn find(&self, target: &str) -> Option<(&ReadQuery, &Row)> {
        self.0.iter().find_map(|(req,reply)|reply.rows.iter().find(|row| matches!(row, Row::Loan{reference,..}|Row::Venue{reference,..} if reference==target)).map(|row|(&req.query,row)))
    }

    pub fn eligible(&self, scope: &Scope, target: &str) -> Result<bool, Stop> {
        let (query, row) = self.find(target).ok_or(Stop::Changed)?;
        self.rows(|q| q == query)?;
        Ok(self.classify(scope, query, row, self.boundary(scope), false)? == Finding::Eligible)
    }

    pub fn matches_domain(&self, target: &str, kind: SchoolKind) -> bool {
        matches!(
            (self.find(target), kind),
            (Some((_, Row::Loan { .. })), SchoolKind::Renew)
                | (Some((_, Row::Venue { .. })), SchoolKind::Reserve)
        )
    }

    pub fn requests(&self) -> impl Iterator<Item = &ReadRequest> {
        self.0.iter().map(|(r, _)| r)
    }

    pub fn add(&mut self, requests: &[ReadRequest], replies: &[ReadReply]) -> Result<(), Stop> {
        if requests.len() != replies.len() {
            return Err(Stop::Incomplete);
        }
        for request in requests {
            let reply = replies
                .iter()
                .find(|r| r.id == request.id)
                .ok_or(Stop::Incomplete)?;
            if self.requests().any(|old| old.id == request.id) {
                return Err(Stop::Duplicate);
            }
            if let Some(pos) = self
                .0
                .iter()
                .position(|(old, _)| old.query == request.query)
            {
                self.0[pos] = (request.clone(), reply.clone());
            } else {
                self.0.push((request.clone(), reply.clone()));
            }
        }
        let mut seen = BTreeSet::new();
        for (req, res) in &self.0 {
            for row in &res.rows {
                match (&req.query, row) {
                    (ReadQuery::Loans, Row::Loan { reference, .. })
                    | (ReadQuery::Venues { .. }, Row::Venue { reference, .. }) => {
                        if !seen.insert(reference) {
                            return Err(Stop::Duplicate);
                        }
                    }
                    (ReadQuery::Calendar { .. }, Row::Calendar { .. }) => {}
                    _ => return Err(Stop::Changed),
                }
            }
        }
        Ok(())
    }

    fn rows(
        &self,
        matches: impl Fn(&ReadQuery) -> bool,
    ) -> Result<Vec<(&ReadQuery, &[Row])>, Stop> {
        let mut all = Vec::new();
        for (request, reply) in &self.0 {
            if !matches(&request.query) {
                continue;
            }
            match reply.status {
                Coverage::Complete => all.push((&request.query, reply.rows.as_slice())),
                Coverage::Partial | Coverage::Stale => return Err(Stop::Incomplete),
                Coverage::Unsupported => return Err(Stop::Unsupported),
                Coverage::Failed => return Err(Stop::Failed),
            }
        }
        if all.is_empty() {
            return Err(Stop::Incomplete);
        }
        Ok(all)
    }

    /// 只有日期的未来安排可比较应还日，不能用零点代替实际时刻。
    pub fn next(
        &self,
        kind: CalendarKind,
        now: NaiveDateTime,
    ) -> Result<(NaiveDate, Option<NaiveDateTime>), Stop> {
        let sources =
            self.rows(|q| matches!(q, ReadQuery::Calendar { kind: k, .. } if *k == kind))?;
        let mut upcoming = vec![];
        for (source, rows) in sources {
            for row in rows {
                let Row::Calendar {
                    date,
                    start,
                    not_arranged: false,
                    ..
                } = row
                else {
                    return Err(Stop::Incomplete);
                };
                let day = start
                    .map(|at| at.date())
                    .or(*date)
                    .ok_or(Stop::Incomplete)?;
                if date.is_some_and(|date| date != day)
                    || matches!(source, ReadQuery::Calendar { date: Some(d), .. } if *d != day)
                    || (day == now.date() && start.is_none())
                {
                    return Err(Stop::Incomplete);
                }
                if day >= now.date() && start.is_none_or(|t| t > now) {
                    upcoming.push((day, *start));
                }
            }
        }
        upcoming.into_iter().min().ok_or(Stop::NoMatch)
    }

    fn available(
        &self,
        source: CalendarKind,
        start: NaiveDateTime,
        end: NaiveDateTime,
    ) -> Result<bool, Stop> {
        let calendars = self.rows(|query| {
            matches!(query, ReadQuery::Calendar { kind, date: Some(day) }
                if *day == start.date() && super::scope::calendar_source(*kind) == source)
        })?;
        for (query, rows) in calendars {
            let free = matches!(
                query,
                ReadQuery::Calendar {
                    kind: CalendarKind::Free,
                    ..
                }
            );
            let mut fits = !free;
            for row in rows {
                let Row::Calendar {
                    start: Some(a),
                    end: Some(b),
                    not_arranged: false,
                    ..
                } = row
                else {
                    return Err(Stop::Incomplete);
                };
                if a >= b || a.date() > start.date() || b.date() < start.date() {
                    return Err(Stop::Incomplete);
                }
                if free {
                    fits |= *a <= start && end <= *b;
                } else {
                    fits &= *b <= start || end <= *a;
                }
            }
            if !fits {
                return Ok(false);
            }
        }
        Ok(true)
    }

    pub fn interval(
        &self,
        scope: &Scope,
        query: &ReadQuery,
        start: NaiveDateTime,
        end: NaiveDateTime,
        strict_window: bool,
    ) -> Result<Finding, Stop> {
        if start >= end {
            return Err(Stop::Incomplete);
        }
        if start <= scope.now
            || (strict_window
                && !scope
                    .plan
                    .filter(query)?
                    .window(start.date())?
                    .includes(start, end))
        {
            return Ok(Finding::OutsideWindow);
        }
        for source in scope.plan.conflict_sources(start.date()) {
            if !self.available(source, start, end)? {
                return Ok(Finding::Conflict);
            }
        }
        Ok(Finding::Eligible)
    }

    pub fn boundary(&self, scope: &Scope) -> Result<Option<NaiveDate>, Stop> {
        match scope.due_before() {
            Some(Boundary::Date(day)) => Ok(Some(day)),
            Some(Boundary::Next(kind)) => self.next(kind, scope.now).map(|v| Some(v.0)),
            None => Ok(None),
        }
    }

    fn classify(
        &self,
        scope: &Scope,
        query: &ReadQuery,
        row: &Row,
        before: Result<Option<NaiveDate>, Stop>,
        strict_window: bool,
    ) -> Result<Finding, Stop> {
        let filters = scope.plan.filter(query)?;
        match row {
            Row::Loan {
                title,
                due_date,
                can_renew_times,
                ..
            } => {
                if !filters.matches(title, &[])? {
                    return Ok(Finding::Excluded);
                }
                let (Some(due), Some(times)) = (*due_date, *can_renew_times) else {
                    return Err(Stop::Incomplete);
                };
                if times < filters.minimum_renewals.unwrap_or(1).max(1) {
                    return Ok(Finding::Ineligible);
                }
                Ok(match before? {
                    Some(day) if due == day => Finding::SameDay,
                    Some(day) if due > day => Finding::Later,
                    _ => Finding::Eligible,
                })
            }
            Row::Venue {
                levels,
                start,
                end,
                available,
                restriction,
                ..
            } => {
                if !matches!(query, ReadQuery::Venues { date, .. } if *date == start.date()) {
                    return Err(Stop::Incomplete);
                }
                if !filters.matches(&levels.join(" · "), levels)? {
                    return Ok(Finding::Excluded);
                }
                if !available {
                    return Ok(Finding::Unavailable);
                }
                if restriction.is_some() {
                    return Ok(Finding::Restricted);
                }
                self.interval(scope, query, *start, *end, strict_window)
            }
            Row::Calendar { .. } => Err(Stop::Unrelated),
        }
    }

    pub fn candidates(&self, scope: &Scope, kind: SchoolKind) -> Result<Candidates<'_>, Stop> {
        let before = if kind == SchoolKind::Renew {
            self.boundary(scope)?
        } else {
            None
        };
        let sources = self.rows(|query| {
            matches!(
                (kind, query),
                (SchoolKind::Renew, ReadQuery::Loans)
                    | (SchoolKind::Reserve, ReadQuery::Venues { .. })
            )
        })?;
        let mut out = Candidates::new();
        for (source, rows) in sources {
            for row in rows {
                let (Row::Loan { reference, .. } | Row::Venue { reference, .. }) = row else {
                    return Err(Stop::Changed);
                };
                if self.classify(scope, source, row, Ok(before), true)? == Finding::Eligible {
                    out.insert(reference, row);
                }
            }
        }
        Ok(out)
    }
}
