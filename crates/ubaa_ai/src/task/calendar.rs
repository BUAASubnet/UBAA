//! 任务日历只读适配。账号、路线和原订单身份均由本机提供。
mod cache;
mod day;
mod sources;
#[cfg(test)]
mod tests;

use super::{CalendarKind, Coverage, ReadQuery, ReadReply, ReadRequest, Row, TaskError};
use crate::{
    AiError, CampusContext,
    campus::{self, Source},
};
use chrono::{Timelike, Utc};
use ubaa_core::facade::{AgendaTime, CampusArea, ConnectionMode, RoutePolicy, UbaaClient};
use ubaa_tools::exams::term_exams;

#[derive(Clone, Copy, Debug, Default)]
pub struct CalendarOptions {
    /// 写前复读和订单回查必须要求在线刷新。
    pub refresh: bool,
    /// 仅限本次已按原路线核实的北京预约，普通查询不传。
    pub exclude_order_id: Option<i32>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CalendarOrigin {
    Online,
    Cache,
    Local,
    Missing,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CalendarEvidence {
    pub source: Source,
    /// 学校明确要求认证时，交还当前任务票，不拿旧缓存替代在线核实。
    pub authentication_required: bool,
    pub origin: CalendarOrigin,
    pub status: Coverage,
    pub route: Option<ConnectionMode>,
    /// 该来源所需范围中最早的核实时间，单位为 Unix 秒。
    pub verified_at: Option<i64>,
    pub ttl_seconds: Option<i64>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct CalendarRead {
    pub reply: ReadReply,
    /// 仅供本机复核与展示，不拼进模型上下文。
    pub sources: Vec<CalendarEvidence>,
}

/// 按已授权的单个日历请求查询。
/// # Errors
/// 查询形状不符、账号代次失效或绑定不一致时终止，不投递旧账号数据。
pub async fn read_calendar(
    client: &UbaaClient,
    context: &CampusContext,
    request: &ReadRequest,
    options: CalendarOptions,
) -> Result<CalendarRead, TaskError> {
    let ReadQuery::Calendar { kind, date } = request.query else {
        return Err(TaskError::InvalidCall);
    };
    if !context.ttl_seconds.valid()
        || (kind == CalendarKind::Exams) != date.is_none()
        || options.exclude_order_id.is_some_and(|id| {
            id <= 0
                || !matches!(kind, CalendarKind::Busy | CalendarKind::Free)
                || context.account_scope.effective_campus() != CampusArea::Beijing
        })
    {
        return Err(TaskError::InvalidCall);
    }
    let reader = Reader {
        client,
        context,
        refresh: options.refresh,
    };
    reader.check()?;
    let (mut rows, mut sources) = if let Some(date) = date {
        Box::pin(reader.day(kind, date, options.exclude_order_id)).await?
    } else {
        reader.exam_rows().await?
    };
    reader.check()?;
    let now = Utc::now().timestamp();
    for source in &mut sources {
        if let (Some(at), Some(ttl)) = (source.verified_at, source.ttl_seconds)
            && !now
                .checked_sub(at)
                .is_some_and(|age| (0..=ttl).contains(&age))
        {
            source.degrade(Coverage::Stale);
        }
    }
    let status = combined(&sources);
    if kind == CalendarKind::Free && status != Coverage::Complete {
        rows.clear();
    }
    Ok(CalendarRead {
        reply: ReadReply {
            id: request.id,
            status,
            rows,
        },
        sources,
    })
}

fn combined(sources: &[CalendarEvidence]) -> Coverage {
    let Some(first) = sources.first() else {
        return Coverage::Failed;
    };
    if sources.iter().all(|s| s.status == first.status) {
        return first.status;
    }
    if sources
        .iter()
        .all(|s| matches!(s.status, Coverage::Complete | Coverage::Stale))
    {
        return Coverage::Stale;
    }
    Coverage::Partial
}

impl CalendarEvidence {
    fn missing(&mut self) {
        self.origin = CalendarOrigin::Missing;
        self.route = None;
        self.verified_at = None;
        if self.status == Coverage::Complete {
            self.status = Coverage::Failed;
        }
    }

    fn degrade(&mut self, status: Coverage) {
        self.status = match (self.status, status) {
            (Coverage::Unsupported, _) | (_, Coverage::Unsupported) => Coverage::Unsupported,
            (Coverage::Failed, _) | (_, Coverage::Failed) => Coverage::Failed,
            (Coverage::Partial, _) | (_, Coverage::Partial) => Coverage::Partial,
            (Coverage::Stale, _) | (_, Coverage::Stale) => Coverage::Stale,
            (Coverage::Complete, Coverage::Complete) => Coverage::Complete,
        };
    }

    fn apply(&mut self, state: campus::Coverage) {
        self.degrade(match state {
            campus::Coverage::Complete => Coverage::Complete,
            campus::Coverage::Partial => Coverage::Partial,
            campus::Coverage::Stale => Coverage::Stale,
            campus::Coverage::Missing => return self.missing(),
        });
    }
}

struct Reader<'a> {
    client: &'a UbaaClient,
    context: &'a CampusContext,
    refresh: bool,
}

fn cancelled() -> TaskError {
    AiError::Cancelled.into()
}

fn now() -> AgendaTime {
    AgendaTime::new(Utc::now().with_nanosecond(0).expect("整秒").fixed_offset())
}

fn name(raw: &str) -> String {
    raw.trim().chars().take(64).collect()
}

impl Reader<'_> {
    fn check(&self) -> Result<(), TaskError> {
        let ctx = self.context;
        ctx.guard.check().map_err(|_| cancelled())?;
        self.client
            .shared_account_guard()
            .ok_or_else(cancelled)?
            .check()
            .map_err(|_| cancelled())?;
        if ctx
            .cache
            .as_ref()
            .is_some_and(|cache| !cache.matches_agenda_account(&ctx.agenda))
            || self.client.account_scope().effective_campus()
                != ctx.account_scope.effective_campus()
            || matches!(
                (self.client.default_route_policy(), ctx.route),
                (RoutePolicy::Direct, ConnectionMode::WebVpn)
                    | (RoutePolicy::WebVpn, ConnectionMode::Direct)
            )
        {
            return Err(cancelled());
        }
        Ok(())
    }

    async fn exam_rows(&self) -> Result<(Vec<Row>, Vec<CalendarEvidence>), TaskError> {
        let exams = self.exams().await?;
        let mut evidence = exams.snapshot.finish();
        let mut rows = vec![];
        if let Some(record) = exams.record {
            match term_exams(
                &record.scope,
                Some(&record),
                now(),
                self.context.ttl_seconds.exam,
            ) {
                Ok(term) => {
                    evidence.apply(term.coverage);
                    rows.extend(term.arranged.into_iter().map(|exam| Row::Calendar {
                        name: name(&exam.name),
                        date: Some(exam.date),
                        start: exam.start.map(|at| at.datetime.naive_local()),
                        end: exam.end.map(|at| at.datetime.naive_local()),
                        not_arranged: false,
                    }));
                    rows.extend(term.not_arranged.into_iter().map(|title| Row::Calendar {
                        name: name(&title),
                        date: None,
                        start: None,
                        end: None,
                        not_arranged: true,
                    }));
                }
                Err(_) => evidence.degrade(Coverage::Failed),
            }
        }
        Ok((rows, vec![evidence]))
    }
}
