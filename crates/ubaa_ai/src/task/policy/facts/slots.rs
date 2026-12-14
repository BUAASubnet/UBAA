//! 读结果只能为自建事项提供参数，不能授予学校操作。复查时连同时段的原对象一起比较。
use super::{CalendarKind, Facts, Finding, NaiveDateTime, ReadQuery, Row, SchoolKind, Scope, Stop};

#[derive(PartialEq, Eq)]
pub(in crate::task::policy) struct Slot<'a> {
    pub start: NaiveDateTime,
    pub end: NaiveDateTime,
    source: Option<&'a Row>,
}

fn unique<T>(mut items: impl Iterator<Item = T>) -> Result<T, Stop> {
    let first = items.next().ok_or(Stop::NoMatch)?;
    if items.next().is_some() {
        return Err(Stop::Incomplete);
    }
    Ok(first)
}

impl Facts {
    pub(in crate::task::policy) fn unique_slot(&self, scope: &Scope) -> Result<Slot<'_>, Stop> {
        if !scope.plan.covered() {
            return Err(Stop::Incomplete);
        }
        let sources = self.rows(|_| true)?;
        if scope.plan.venues() {
            let candidates = self.candidates(scope, SchoolKind::Reserve)?;
            let row = unique(candidates.into_values())?;
            let Row::Venue { start, end, .. } = row else {
                return Err(Stop::Changed);
            };
            return Ok(Slot {
                start: *start,
                end: *end,
                source: Some(row),
            });
        }
        let (first, _) = sources.first().ok_or(Stop::Incomplete)?;
        let ReadQuery::Calendar {
            date: Some(date), ..
        } = first
        else {
            return Err(Stop::Incomplete);
        };
        let window = scope.plan.filter(first)?.window(*date)?;
        let mut slots = vec![];
        let mut busy = vec![];
        let schedule = scope.plan.has(CalendarKind::Schedule);
        let mut free = false;
        for (query, rows) in sources {
            let ReadQuery::Calendar {
                kind,
                date: Some(day),
            } = query
            else {
                continue;
            };
            if schedule && *kind != CalendarKind::Schedule {
                continue;
            }
            free |= *kind == CalendarKind::Free;
            for row in rows {
                let Row::Calendar {
                    name,
                    start: Some(start),
                    end: Some(end),
                    not_arranged: false,
                    ..
                } = row
                else {
                    return Err(Stop::Incomplete);
                };
                if start >= end || start.date() != *day {
                    return Err(Stop::Incomplete);
                }
                if *kind == CalendarKind::Busy {
                    busy.push((*start, *end));
                    continue;
                }
                let (a, b) = if *kind == CalendarKind::Free {
                    ((*start).max(window.start), (*end).min(window.end))
                } else {
                    (*start, *end)
                };
                if a < b
                    && scope.plan.filter(query)?.matches(name, &[])?
                    && self.interval(scope, query, a, b, true)? == Finding::Eligible
                {
                    slots.push(Slot {
                        start: a,
                        end: b,
                        source: Some(row),
                    });
                }
            }
        }
        // 只有占用数据时，在完整时间窗口里求补集，嵌套占用不产生假空档。
        if !schedule && !free {
            busy.sort_unstable();
            let mut cursor = window.start;
            busy.push((window.end, window.end));
            for (start, end) in busy {
                let stop = start.min(window.end);
                if cursor > scope.now && window.includes(cursor, stop) {
                    slots.push(Slot {
                        start: cursor,
                        end: stop,
                        source: None,
                    });
                }
                cursor = cursor.max(end);
                if cursor >= window.end {
                    break;
                }
            }
        }
        unique(slots.into_iter())
    }
}
