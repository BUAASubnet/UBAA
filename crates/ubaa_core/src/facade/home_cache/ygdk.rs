//! 观察周期是本地日历分桶，不推断学校教学周或统计清零规则。
use crate::facade::{
    CacheCompleteness, CacheError, CachePayload, CachePublication, CacheQuery, CacheReadTicket,
    CacheRecord, CacheResult, CacheScope, CachedYgdkOverview, ConnectionMode, OfflineCache,
};
use chrono::{Datelike, FixedOffset, NaiveDate};
fn campus_day(now: i64) -> CacheResult<NaiveDate> {
    chrono::DateTime::from_timestamp(now, 0)
        .map(|date| {
            date.with_timezone(&FixedOffset::east_opt(8 * 3600).expect("固定校园时区"))
                .date_naive()
        })
        .ok_or(CacheError::InvalidInput)
}

pub(in crate::facade) fn selection_scope(
    route: ConnectionMode,
    now: i64,
) -> CacheResult<CacheScope> {
    let day = campus_day(now)?;
    let monday = day
        .checked_sub_days(chrono::Days::new(u64::from(
            day.weekday().num_days_from_monday(),
        )))
        .ok_or(CacheError::InvalidInput)?;
    Ok(CacheScope {
        route,
        query: CacheQuery::YgdkOverviewSelection {
            week_start: monday.to_string(),
        },
    })
}
pub(in crate::facade) fn period_scope(
    parent: &CacheScope,
    data: &CachedYgdkOverview,
) -> CacheResult<CacheScope> {
    let CacheQuery::YgdkOverviewSelection { week_start } = &parent.query else {
        return Err(CacheError::InvalidInput);
    };
    let scope = CacheScope {
        route: parent.route,
        query: CacheQuery::YgdkOverviewPeriod {
            classify_id: data.classify_id,
            term_id: data.summary.term_id,
            week_start: week_start.clone(),
        },
    };
    scope.validate()?;
    Ok(scope)
}
pub(in crate::facade) fn merge_counts(
    value: &mut crate::domain::YgdkOverview,
    record: Option<CacheRecord>,
    now: i64,
) -> CacheResult<()> {
    if let Some(CacheRecord {
        payload: CachePayload::YgdkOverview(mut previous),
        fetched_at,
        ..
    }) = record
    {
        previous.trim_to_source_date(fetched_at, now)?;
        if previous.classify_id == value.classify_id
            && previous.summary.term_id == value.summary.term_id
        {
            value.retained_counts =
                crate::cache::retain_ygdk_counts(&mut value.summary, &previous.summary);
            value.complete &= !value.retained_counts;
        }
    }
    Ok(())
}

pub(super) fn publish(
    cache: &OfflineCache,
    parent: &CacheReadTicket,
    data: &CachedYgdkOverview,
    began_at: i64,
    fetched_at: i64,
    complete: bool,
) -> CacheResult<(CacheScope, CachePublication)> {
    // 允许跨午夜自然完成，仅校对父选择范围本身仍归属于发起日期。
    if parent.scope() != &selection_scope(parent.scope().route, began_at)? {
        return Err(CacheError::Superseded);
    }
    let scope = period_scope(parent.scope(), data)?;
    let completeness = if complete {
        CacheCompleteness::Complete
    } else {
        CacheCompleteness::Partial
    };
    cache.repository(|repository| {
        let child = repository.begin_read_guarded(scope.clone(), parent)?;
        let publication = repository.publish_guarded(
            &child,
            parent,
            CachePayload::YgdkOverview(data.clone()),
            fetched_at,
            completeness,
        )?;
        let _ = repository.publish(
            parent,
            CachePayload::YgdkOverviewSelection {
                classify_id: data.classify_id,
                term_id: data.summary.term_id,
            },
            fetched_at,
            completeness,
        )?;
        Ok((scope, publication))
    })
}
pub(in crate::facade) fn read(
    cache: &OfflineCache,
    route: ConnectionMode,
    now: i64,
) -> CacheResult<Option<CacheRecord>> {
    read_with(|scope| cache.read(scope, now), route, now)
}

pub(in crate::facade) fn read_in_batch(
    batch: &mut crate::cache::ReadBatch<'_>,
    route: ConnectionMode,
    now: i64,
) -> CacheResult<Option<CacheRecord>> {
    read_with(|scope| batch.read(scope, now), route, now)
}

fn read_with(
    mut read_fn: impl FnMut(&CacheScope) -> CacheResult<Option<CacheRecord>>,
    route: ConnectionMode,
    now: i64,
) -> CacheResult<Option<CacheRecord>> {
    let parent = selection_scope(route, now)?;
    let Some(index) = read_fn(&parent)? else {
        return Ok(None);
    };
    let CachePayload::YgdkOverviewSelection {
        classify_id,
        term_id,
    } = index.payload
    else {
        return Err(CacheError::Corrupt);
    };
    let CacheQuery::YgdkOverviewSelection { week_start } = parent.query else {
        unreachable!()
    };
    let scope = CacheScope {
        route,
        query: CacheQuery::YgdkOverviewPeriod {
            classify_id,
            term_id,
            week_start,
        },
    };
    let Some(mut record) = read_fn(&scope)? else {
        return Ok(None);
    };
    let CachePayload::YgdkOverview(data) = &mut record.payload else {
        return Err(CacheError::Corrupt);
    };
    data.trim_to_source_date(record.fetched_at, now)?;
    Ok(Some(record))
}
