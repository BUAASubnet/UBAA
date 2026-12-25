//! 观察周期是本地日历分桶，不推断学校教学周或统计清零规则。
use super::{
    CacheError, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope, CachedYgdkOverview,
};
use crate::domain::ConnectionMode;
use chrono::{Datelike, FixedOffset, NaiveDate};
fn campus_day(now: i64) -> CacheResult<NaiveDate> {
    chrono::DateTime::from_timestamp(now, 0)
        .map(|date| {
            date.with_timezone(&FixedOffset::east_opt(8 * 3600).expect("固定校园时区"))
                .date_naive()
        })
        .ok_or(CacheError::InvalidInput)
}

pub(crate) fn selection_scope(route: ConnectionMode, now: i64) -> CacheResult<CacheScope> {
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
pub(crate) fn period_scope(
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
pub(crate) fn merge_counts(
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
