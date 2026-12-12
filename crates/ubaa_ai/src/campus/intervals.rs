use super::{
    Conflict, Interval, QueryError, UiItem,
    entries::{Row, id},
};
use chrono::{DateTime, Duration, FixedOffset, NaiveDate, NaiveTime};
use chrono_tz::Asia::Shanghai;
use std::collections::{BTreeMap, BTreeSet};

pub(super) type Time = DateTime<FixedOffset>;

pub(super) fn midnight(day: NaiveDate) -> Result<Time, QueryError> {
    day.and_time(NaiveTime::MIN)
        .and_local_timezone(Shanghai)
        .single()
        .map(|t| t.fixed_offset())
        .ok_or(QueryError::InvalidRange)
}

#[derive(Clone, Copy)]
pub(super) struct Span {
    pub start: Time,
    pub end: Time,
}

impl Span {
    pub fn new(start: Time, end: Time) -> Self {
        Self { start, end }
    }
    pub fn intersection(self, other: Self) -> Option<Self> {
        let start = self.start.max(other.start);
        let end = self.end.min(other.end);
        (start < end).then_some(Self { start, end })
    }
    pub fn contains(self, at: Time) -> bool {
        self.start <= at && at < self.end
    }
    fn interval(self) -> Interval {
        Interval {
            start: self.start.to_rfc3339(),
            end: self.end.to_rfc3339(),
        }
    }
}

// 同一时刻的起止一起处理，只输出参与者集合不变的实际交集。
pub(super) fn conflicts(rows: &[Row<'_>]) -> (Vec<Conflict>, Vec<UiItem>) {
    let mut changes = BTreeMap::<Time, Vec<(usize, bool)>>::new();
    for (i, row) in rows.iter().enumerate() {
        if let Some(span) = row.span() {
            changes.entry(span.start).or_default().push((i, true));
            changes.entry(span.end).or_default().push((i, false));
        }
    }
    let mut result = Vec::new();
    let mut active = BTreeSet::new();
    let mut used = BTreeSet::new();
    let mut previous = None;
    for (time, events) in changes {
        if let Some(start) = previous
            && active.len() > 1
        {
            result.push(Conflict {
                interval: Span::new(start, time).interval(),
                ids: active.iter().copied().map(id).collect(),
            });
            used.extend(active.iter().copied());
        }
        for (i, begin) in events {
            if begin {
                active.insert(i);
            } else {
                active.remove(&i);
            }
        }
        previous = Some(time);
    }
    (result, used.into_iter().map(|i| rows[i].ui(i)).collect())
}

// 占用已按开始时间排序。游标始终位于已见区间最晚的结束处，嵌套事项不会产生假空档。
fn gaps(window: Span, rows: &[Row<'_>], minimum: Duration, out: &mut Vec<Interval>) {
    let mut cursor = window.start;
    for busy in rows.iter().filter_map(Row::span) {
        if busy.start >= window.end {
            break;
        }
        if busy.start - cursor >= minimum {
            out.push(Span::new(cursor, busy.start).interval());
        }
        cursor = cursor.max(busy.end);
    }
    if window.end - cursor >= minimum {
        out.push(Span::new(cursor, window.end).interval());
    }
}

pub(super) fn study(
    rows: &[Row<'_>],
    bounds: Span,
    now: Time,
    start: u16,
    end: u16,
    min: u16,
) -> Result<Vec<Interval>, QueryError> {
    let minimum = Duration::minutes(i64::from(min));
    let mut slots = Vec::new();
    let Some(future) = bounds.intersection(Span::new(now, bounds.end)) else {
        return Ok(slots);
    };
    if start == 0 && end == 1440 {
        gaps(future, rows, minimum, &mut slots);
        return Ok(slots);
    }
    let mut day = future.start.date_naive();
    if start > end {
        day = day.pred_opt().ok_or(QueryError::InvalidRange)?;
    }
    while day < bounds.end.date_naive() {
        let base = midnight(day)?;
        let start_time = base + Duration::minutes(i64::from(start));
        let end_time =
            base + Duration::minutes(i64::from(end) + if start > end { 1440 } else { 0 });
        if let Some(window) = Span::new(start_time, end_time).intersection(future) {
            gaps(window, rows, minimum, &mut slots);
        }
        day = day.succ_opt().ok_or(QueryError::InvalidRange)?;
    }
    Ok(slots)
}
