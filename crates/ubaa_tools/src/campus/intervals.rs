use super::{
    Conflict, Interval, QueryError, UiItem,
    entries::{Row, id},
};
use chrono::{DateTime, Duration, FixedOffset, NaiveDate, NaiveTime};
use chrono_tz::Asia::Shanghai;
use std::collections::{BTreeMap, BTreeSet};

pub(super) type Time = DateTime<FixedOffset>;

pub fn overlaps<Point: Ord>((start, end): (Point, Point), (left, right): (Point, Point)) -> bool {
    start.max(left) < end.min(right)
}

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
    let busy = rows
        .iter()
        .filter_map(Row::span)
        .map(|span| (span.start, span.end));
    for (start, end) in free_intervals(window.start, window.end, busy, minimum) {
        out.push(Span::new(start, end).interval());
    }
}

/// 从窗口中扣除按开始时间升序排列的占用区间，保留达到最短时长的空档。
pub fn free_intervals<TimePoint: Copy + Ord + std::ops::Sub<Output = Duration>>(
    start: TimePoint,
    end: TimePoint,
    busy: impl IntoIterator<Item = (TimePoint, TimePoint)>,
    minimum: Duration,
) -> Vec<(TimePoint, TimePoint)> {
    let mut cursor = start;
    let mut out = vec![];
    for (left, right) in busy {
        if left >= end {
            break;
        }
        if left - cursor >= minimum {
            out.push((cursor, left));
        }
        cursor = cursor.max(right);
    }
    if end - cursor >= minimum {
        out.push((cursor, end));
    }
    out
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

/// 只有时间，不携带占用来源的标题、位置或标识。来源不完整时仍能列出已知占用。
pub struct BusyPeriods {
    pub sources: Vec<super::SourceStatus>,
    pub intervals: Vec<Interval>,
}

/// 沿用冲突与空档查询的占用规则，将相交或相邻的半开区间合并。
/// # Errors
/// 日期范围或缓存有效期无效时返回查询错误。
pub fn busy(
    scope: &ubaa_core::facade::AgendaQuery,
    agenda: &ubaa_core::facade::AgendaQueryResult,
    weeks: &[ubaa_core::facade::Week],
    ttl: impl Into<super::CampusTtl>,
    account: ubaa_core::facade::AccountScope,
) -> Result<BusyPeriods, QueryError> {
    let request = super::CampusQuery {
        from: scope.from,
        to: scope.to,
        task: super::CampusTask::Conflicts,
        include_titles: false,
        include_locations: false,
    };
    let data = super::prepare(&request, scope, agenda, weeks, ttl.into(), account)?;
    let mut spans: Vec<Span> = Vec::new();
    for span in data.rows.iter().filter_map(Row::span) {
        if let Some(last) = spans.last_mut()
            && span.start <= last.end
        {
            last.end = last.end.max(span.end);
        } else {
            spans.push(span);
        }
    }
    Ok(BusyPeriods {
        sources: data.sources,
        intervals: spans.into_iter().map(Span::interval).collect(),
    })
}
