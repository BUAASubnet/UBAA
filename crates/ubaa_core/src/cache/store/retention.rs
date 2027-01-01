//! 写入时确定保留等级，容量压力下按索引选择淘汰对象。
use super::{
    CacheError, CacheLimits, CachePayload, CacheRecord, CacheResult, Connection, Crypto, load_body,
};
use crate::cache::CacheQuery;
use chrono::{DateTime, FixedOffset, NaiveDate, NaiveDateTime, TimeZone, Utc};

const DAY: i64 = 86_400;
#[derive(Clone, Copy, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub(super) enum Priority {
    Expired,
    Ordinary,
    Recent,
    Stable,
    Active,
}
#[derive(Default)]
pub(super) struct Context {
    terms: Vec<String>,
}
impl Context {
    pub(super) fn load(db: &Connection, crypto: &Crypto, now: i64) -> CacheResult<Self> {
        let mut result = Self::default();
        let key = CacheQuery::ScheduleTerms.key()?;
        if let Some(body) = load_body(db, &key)?
            && let Ok(record) = crypto.open::<CacheRecord>(&body, &key)
            && record.scope.query == CacheQuery::ScheduleTerms
        {
            result.observe(&record, now);
        }
        Ok(result)
    }
    fn observe(&mut self, record: &CacheRecord, now: i64) {
        if record.scope.query != CacheQuery::ScheduleTerms {
            return;
        }
        self.terms.clear();
        if !record.is_fresh(now, DAY) {
            return;
        }
        if let CachePayload::Terms(terms) = &record.payload {
            let selected: Vec<_> = terms.iter().filter(|v| v.selected).collect();
            if selected.len() == 1 && !selected[0].item_code.is_empty() {
                self.terms.push(selected[0].item_code.clone());
            }
        }
    }
    fn academic(&self, term: &str) -> Priority {
        if self.terms.iter().any(|value| value == term) {
            Priority::Active
        } else {
            Priority::Stable
        }
    }
}
fn campus_time(raw: &str) -> Option<i64> {
    let parsed = NaiveDateTime::parse_from_str(raw, "%Y-%m-%d %H:%M:%S").ok()?;
    if parsed.format("%Y-%m-%d %H:%M:%S").to_string() != raw {
        return None;
    }
    Some(
        FixedOffset::east_opt(8 * 3600)?
            .from_local_datetime(&parsed)
            .single()?
            .timestamp(),
    )
}
fn day(raw: &str) -> Option<NaiveDate> {
    let parsed = NaiveDate::parse_from_str(raw, "%Y-%m-%d").ok()?;
    (parsed.format("%Y-%m-%d").to_string() == raw).then_some(parsed)
}
fn day_end(raw: &str) -> Option<i64> {
    Some(
        FixedOffset::east_opt(8 * 3600)?
            .from_local_datetime(&day(raw)?.and_hms_opt(23, 59, 59)?)
            .single()?
            .timestamp(),
    )
}
fn ended(at: Option<i64>, now: i64, unknown: Priority) -> Priority {
    match at {
        Some(end) if end >= now => Priority::Active,
        Some(end) if now.saturating_sub(end) <= 90 * DAY => Priority::Recent,
        Some(_) => Priority::Expired,
        None => unknown,
    }
}
fn best(values: impl Iterator<Item = Priority>) -> Priority {
    values.max().unwrap_or(Priority::Ordinary)
}
pub(super) fn classify(record: &CacheRecord, context: &Context, now: i64) -> Priority {
    let Some(utc) = DateTime::<Utc>::from_timestamp(now, 0) else {
        return Priority::Recent;
    };
    if now < record.last_verified_at {
        return Priority::Recent;
    }
    let today = utc
        .with_timezone(&FixedOffset::east_opt(8 * 3600).expect("固定校园时区"))
        .date_naive();
    if let Some(priority) = query_priority(record, context, today) {
        return priority;
    }
    match &record.payload {
        CachePayload::JudgeDetail(v) => ended(
            v.due_time.as_deref().and_then(campus_time),
            now,
            Priority::Ordinary,
        ),
        CachePayload::JudgeSummaries(items) => best(items.iter().map(|v| {
            ended(
                v.due_time.as_deref().and_then(campus_time),
                now,
                Priority::Recent,
            )
        })),
        CachePayload::SpocDetail(v) => ended(
            v.due_time.as_deref().and_then(campus_time),
            now,
            Priority::Ordinary,
        ),
        CachePayload::SpocAssignments(v) => best(v.assignments.iter().map(|v| {
            ended(
                v.due_time.as_deref().and_then(campus_time),
                now,
                Priority::Recent,
            )
        })),
        CachePayload::CgyyDetail(v) => ended(
            v.reservation_date.as_deref().and_then(day_end),
            now,
            Priority::Recent,
        ),
        CachePayload::CgyyOrders(v) => best(v.content.iter().map(|v| {
            ended(
                v.reservation_date.as_deref().and_then(day_end),
                now,
                Priority::Recent,
            )
        })),
        CachePayload::EvaluationCurrent(_)
        | CachePayload::HangzhouCgyyOrders(_)
        | CachePayload::LibraryLoans(_)
        | CachePayload::LibBookBookings(_) => Priority::Recent,
        CachePayload::Grades(_)
        | CachePayload::GradesOverview(_)
        | CachePayload::Terms(_)
        | CachePayload::Weeks(_)
        | CachePayload::MaskedProfile(_)
        | CachePayload::DisplayProfile(_)
        | CachePayload::CampusProfile(_)
        | CachePayload::DormitoryMeters(_)
        | CachePayload::BykcChosen(_) => Priority::Stable,
        _ => Priority::Ordinary,
    }
}

fn query_priority(record: &CacheRecord, context: &Context, today: NaiveDate) -> Option<Priority> {
    match &record.scope.query {
        CacheQuery::SpocSelection => return Some(Priority::Active),
        CacheQuery::YgdkOverviewSelection { week_start }
        | CacheQuery::YgdkOverviewPeriod { week_start, .. } => {
            return Some(
                if day(week_start).is_some_and(|start| (0..7).contains(&(today - start).num_days()))
                {
                    Priority::Active
                } else {
                    Priority::Recent
                },
            );
        }
        CacheQuery::ScheduleWeek { term, .. } => {
            return Some(context.academic(term));
        }
        CacheQuery::ScheduleToday { date } => {
            return Some(if day(date).is_some_and(|date| date >= today) {
                Priority::Active
            } else {
                Priority::Ordinary
            });
        }
        CacheQuery::SigninToday { date } => {
            return Some(day(date).map_or(Priority::Ordinary, |date| {
                if date < today {
                    Priority::Expired
                } else {
                    Priority::Active
                }
            }));
        }
        CacheQuery::Exams { term } => {
            let mut priority = context.academic(term);
            if let CachePayload::Exams(value) = &record.payload
                && value.arranged.iter().any(|exam| {
                    exam.exam_date
                        .as_deref()
                        .and_then(day)
                        .is_some_and(|date| date >= today)
                })
            {
                priority = Priority::Active;
            }
            return Some(priority);
        }
        _ => {}
    }
    None
}

pub(super) struct Admission<'a> {
    pub db: &'a Connection,
    pub crypto: &'a Crypto,
    pub limits: CacheLimits,
    pub now: i64,
}
pub(super) fn expires(record: &CacheRecord) -> Option<i64> {
    if let CacheQuery::ScheduleToday { date } | CacheQuery::SigninToday { date } =
        &record.scope.query
    {
        return day_end(date);
    }
    match &record.payload {
        CachePayload::JudgeDetail(v) => v.due_time.as_deref().and_then(campus_time),
        CachePayload::SpocDetail(v) => v.due_time.as_deref().and_then(campus_time),
        CachePayload::CgyyDetail(v) => v.reservation_date.as_deref().and_then(day_end),
        CachePayload::HangzhouCgyyOrders(_)
        | CachePayload::LibraryLoans(_)
        | CachePayload::LibBookBookings(_) => Some(record.fetched_at.saturating_add(300)),
        _ => None,
    }
}
impl Admission<'_> {
    pub fn reserve(&self, key: &str, record: &CacheRecord, bytes: usize) -> CacheResult<Priority> {
        let existing: i64 = self.db.query_row(
            "SELECT COALESCE(SUM(byte_len),0) FROM entries WHERE query_key!=?1",
            [key],
            |r| r.get(0),
        )?;
        let mut total =
            existing.cast_unsigned() + u64::try_from(bytes).map_err(|_| CacheError::Capacity)?;
        let mut context = if matches!(
            record.scope.query,
            CacheQuery::ScheduleWeek { .. } | CacheQuery::Exams { .. }
        ) {
            Context::load(self.db, self.crypto, self.now)?
        } else {
            Context::default()
        };
        context.observe(record, self.now);
        if record.scope.query == CacheQuery::ScheduleTerms {
            self.db.execute("UPDATE entries SET retention_class=CASE WHEN subject=?1 THEN ?2 ELSE ?3 END WHERE scope='ScheduleWeek'",rusqlite::params![context.terms.first(),Priority::Active as i64,Priority::Stable as i64])?;
        }
        let incoming = classify(record, &context, self.now);
        if total <= self.limits.soft_bytes {
            return Ok(incoming);
        }
        self.db.execute(
            "UPDATE entries SET retention_class=?1 WHERE expires_at<?2 AND retention_class>?1",
            rusqlite::params![Priority::Expired as i64, self.now.saturating_sub(90 * DAY)],
        )?;
        // 同等级下先淘汰作业正文，避免只留下无法经索引访问的学期数据。
        let mut statement = self.db.prepare(
            "SELECT query_key,byte_len,retention_class FROM entries WHERE query_key!=?1
             ORDER BY retention_class,scope='SpocSelection',expires_at,accessed_at",
        )?;
        let mut rows = statement.query([key])?;
        let mut victims = Vec::new();
        while let Some(row) = rows.next()? {
            let priority: i64 = row.get(2)?;
            if total <= self.limits.soft_bytes
                || priority > incoming as i64
                || (priority >= Priority::Recent as i64 && total <= self.limits.hard_bytes)
            {
                break;
            }
            total = total.saturating_sub(row.get::<_, i64>(1)?.cast_unsigned());
            victims.push(row.get::<_, String>(0)?);
        }
        drop(rows);
        if total > self.limits.hard_bytes {
            return Err(CacheError::Capacity);
        }
        for victim in victims {
            self.db
                .execute("DELETE FROM entries WHERE query_key=?1", [victim])?;
        }
        Ok(incoming)
    }
}
