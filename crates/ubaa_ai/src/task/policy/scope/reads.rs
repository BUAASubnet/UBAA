//! 以资料来源、日期和校区绑定读权限。模型决定顺序和分批，授权与交付检查共用同一范围。
use super::{
    CalendarKind, NaiveDate, ReadQuery, SchoolKind, clauses, negated, personal_time, time,
};
use crate::task::ReadRequest;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Source {
    Calendar(CalendarKind),
    Loans,
    Venues,
}

fn sources(clause: &str) -> impl Iterator<Item = Source> {
    [
        (
            Source::Loans,
            clause.contains("借阅")
                || clause.contains("续借")
                || clause.replace("图书馆", "").contains('书'),
        ),
        (
            Source::Calendar(CalendarKind::Exams),
            clause.contains("考试"),
        ),
        (
            Source::Calendar(CalendarKind::Busy),
            personal_time(clause).is_some_and(|marker| marker != "冲突" || !clause.contains('课')),
        ),
        (
            Source::Calendar(CalendarKind::Schedule),
            clause.contains('课'),
        ),
        (
            Source::Venues,
            clause.contains("研讨室")
                || clause.contains("场地")
                || clause.contains("场次")
                || clause.contains("可约")
                || clause.contains("预约"),
        ),
    ]
    .into_iter()
    .filter_map(|(source, matched)| matched.then_some(source))
}

// 同日占用和空档都能核对冲突。这里只规范化范围，宿主仍执行实际查询。
pub(in crate::task::policy) fn calendar_source(kind: CalendarKind) -> CalendarKind {
    if kind == CalendarKind::Free {
        CalendarKind::Busy
    } else {
        kind
    }
}

fn canonical(query: &ReadQuery) -> ReadQuery {
    match query {
        ReadQuery::Calendar { kind, date } => ReadQuery::Calendar {
            kind: calendar_source(*kind),
            date: *date,
        },
        ReadQuery::Venues { date, campus } => ReadQuery::Venues {
            date: *date,
            campus: campus
                .as_deref()
                .map(|p| p.trim_end_matches("校区").to_owned()),
        },
        ReadQuery::Loans => ReadQuery::Loans,
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub(in crate::task::policy) struct Reads {
    required: Vec<ReadQuery>,
    unresolved: bool,
}

impl Reads {
    pub fn bind(text: &str, days: &[NaiveDate], today: NaiveDate) -> Self {
        let mut denied = Vec::new();
        let mut requested = Vec::new();
        for clause in clauses(text) {
            if clause
                .match_indices(['查', '读'])
                .any(|(at, _)| negated(&clause[..at]))
            {
                denied.extend(sources(clause));
            } else if !negated(clause) && !clause.contains('除') {
                requested.extend(sources(clause).map(|s| (s, clause)));
            }
        }
        let mut result = Self::default();
        for (source, clause) in requested {
            if denied.contains(&source) {
                continue;
            }
            let local = time::dates(clause, today);
            let dates = if local.is_empty() && days.len() == 1 {
                days
            } else {
                &local
            };
            let required = &mut result.required;
            match source {
                Source::Loans => required.push(ReadQuery::Loans),
                Source::Calendar(CalendarKind::Exams) => required.push(ReadQuery::Calendar {
                    kind: CalendarKind::Exams,
                    date: None,
                }),
                Source::Calendar(kind) => {
                    result.unresolved |= dates.is_empty();
                    required.extend(dates.iter().map(|d| ReadQuery::Calendar {
                        kind,
                        date: Some(*d),
                    }));
                }
                Source::Venues => {
                    let place = if days.len() == 1 { text } else { clause };
                    let mut campuses: Vec<_> = ["学院路", "沙河", "杭州"]
                        .into_iter()
                        .filter(|p| place.contains(p))
                        .map(|p| Some(p.to_owned()))
                        .collect();
                    if campuses.is_empty() && !place.contains("校区") {
                        campuses.push(None);
                    }
                    result.unresolved |= dates.is_empty() || campuses.is_empty();
                    for &date in dates {
                        required.extend(
                            campuses
                                .iter()
                                .cloned()
                                .map(|campus| ReadQuery::Venues { date, campus }),
                        );
                    }
                }
            }
        }
        result
    }

    pub fn permits(&self, query: &ReadQuery) -> bool {
        self.required.contains(&canonical(query))
    }

    pub fn covered<'a>(&self, requests: impl Iterator<Item = &'a ReadRequest>) -> bool {
        let actual: Vec<_> = requests.map(|r| canonical(&r.query)).collect();
        !self.unresolved && !actual.is_empty() && self.required.iter().all(|q| actual.contains(q))
    }

    pub fn has(&self, kind: CalendarKind) -> bool {
        self.required
            .iter()
            .any(|q| matches!(q, ReadQuery::Calendar { kind: k, .. } if *k == kind))
    }

    pub fn conflict_sources(&self) -> impl Iterator<Item = CalendarKind> + '_ {
        [CalendarKind::Busy, CalendarKind::Schedule]
            .into_iter()
            .filter(|kind| self.has(*kind) && (*kind == CalendarKind::Busy || self.venues()))
    }

    pub fn venues(&self) -> bool {
        self.required
            .iter()
            .any(|q| matches!(q, ReadQuery::Venues { .. }))
    }

    pub fn derives_slot(&self, school: Option<SchoolKind>) -> bool {
        school.is_none()
            && (self.venues() || self.has(CalendarKind::Busy) || self.has(CalendarKind::Schedule))
    }
}
