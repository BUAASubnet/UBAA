//! 只展开请求当天。完整性按原始范围核对，原单排除仅作用于本次占用计算。
use super::{
    CalendarEvidence, CalendarKind, CalendarOrigin, Coverage, Reader, Row, Source, TaskError,
    cache::Snapshot, cancelled, name, now,
};
use crate::campus::{self, Answer, CampusQuery, CampusTask, Interval, Item, When};
use chrono::{DateTime, NaiveDate, NaiveDateTime};
use ubaa_core::facade::{
    AgendaEntryItem, AgendaNavigation, AgendaQuery, AgendaQueryResult, CacheError,
};

impl Reader<'_> {
    pub async fn day(
        &self,
        kind: CalendarKind,
        date: NaiveDate,
        exclude: Option<i32>,
    ) -> Result<(Vec<Row>, Vec<CalendarEvidence>), TaskError> {
        let request = CampusQuery {
            from: date,
            to: date.succ_opt().ok_or(TaskError::InvalidCall)?,
            task: if kind == CalendarKind::Schedule {
                CampusTask::Schedule
            } else {
                CampusTask::Study {
                    start_minute: 0,
                    end_minute: 1440,
                    min_minutes: 1,
                }
            },
            include_titles: kind == CalendarKind::Schedule,
            include_locations: false,
        };
        let (schedule, others) = if kind == CalendarKind::Schedule {
            (self.schedule(date).await?, Vec::new())
        } else {
            let (schedule, mut exams, orders) =
                futures_util::try_join!(self.schedule(date), self.exams(), self.orders())?;
            // Core 日程按一个明确的学期展开。如果两套学期不对应，不能拿课表学期的考试补缺。
            if exams.term.as_ref() != Some(&schedule.term) {
                exams.snapshot.evidence.degrade(Coverage::Partial);
                exams.snapshot.observations.clear();
            }
            let mut others = vec![exams.snapshot];
            others.extend(orders);
            (schedule, others)
        };
        let context = self.context;
        let scope = AgendaQuery::new(context.route, schedule.term, date, request.to, now());
        let mut snapshots = vec![schedule.snapshot];
        snapshots.extend(others);
        let mut agenda = self.agenda(&request, &scope, &mut snapshots)?;
        let Some(agenda) = agenda.as_mut() else {
            let mut sources = snapshots
                .into_iter()
                .map(Snapshot::finish)
                .collect::<Vec<_>>();
            if kind != CalendarKind::Schedule {
                sources.push(personal(&scope));
            }
            for source in &mut sources {
                source.degrade(Coverage::Failed);
                source.missing();
            }
            return Ok((Vec::new(), sources));
        };
        if let Some(id) = exclude {
            agenda.entries.retain(|entry| !matches!(&entry.item,
                AgendaEntryItem::School(item) if item.navigation == AgendaNavigation::Cgyy { order_id: id }
            ));
        }
        let ttl = context.ttl_seconds;
        let account = context.account_scope;
        let (rows, states) = if kind == CalendarKind::Busy {
            let busy = campus::busy(&scope, agenda, &schedule.weeks, ttl, account)
                .map_err(|_| TaskError::InvalidCall)?;
            (times(busy.intervals, "占用")?, busy.sources)
        } else {
            let projected = campus::query(&request, &scope, agenda, &schedule.weeks, ttl, account)
                .map_err(|_| TaskError::InvalidCall)?
                .model;
            let rows = match projected.answer {
                Answer::Items { items } => items
                    .into_iter()
                    .map(|item| class(item, date))
                    .collect::<Result<_, _>>()?,
                Answer::Study { slots } => times(slots, "空档")?,
                Answer::Unknown => Vec::new(),
                Answer::Conflicts { .. } => return Err(TaskError::InvalidReply),
            };
            (rows, projected.sources)
        };
        let mut sources = snapshots
            .into_iter()
            .map(Snapshot::finish)
            .collect::<Vec<_>>();
        for state in states {
            if state.source == Source::Personal {
                sources.push(personal(&scope));
            }
            let evidence = sources
                .iter_mut()
                .find(|s| s.source == state.source)
                .ok_or(TaskError::InvalidReply)?;
            evidence.apply(state.state);
        }
        Ok((rows, sources))
    }

    fn agenda(
        &self,
        request: &CampusQuery,
        scope: &AgendaQuery,
        snapshots: &mut [Snapshot],
    ) -> Result<Option<AgendaQueryResult>, TaskError> {
        let ctx = self.context;
        let features: Vec<_> = snapshots
            .iter()
            .filter(|s| !s.observations.is_empty())
            .filter_map(|s| s.evidence.source.feature())
            .collect();
        let result = match &ctx.cache {
            Some(cache) if features.len() != snapshots.len() => {
                cache.query_agenda_sources(&ctx.agenda, scope, &features)
            }
            cache => request.read(scope, &ctx.agenda, cache.as_ref(), ctx.account_scope),
        };
        let mut result = match result {
            Ok(value) => value,
            Err(CacheError::Inactive | CacheError::Superseded) => return Err(cancelled()),
            Err(_) => return Ok(None),
        };
        // 账号库的缓存键不含路线。校验本次日程事务实际读到的范围，拒绝异路线或被替换的内容。
        for snapshot in snapshots {
            let feature = snapshot.evidence.source.feature();
            if let Some(source) = result.sources.iter().find(|s| Some(s.feature) == feature)
                && source.observations != snapshot.observations
            {
                snapshot.evidence.degrade(Coverage::Partial);
                snapshot.observations.clear();
                result.entries.retain(|entry| !matches!(&entry.item, AgendaEntryItem::School(item) if Some(item.navigation.feature()) == feature));
            }
        }
        Ok(Some(result))
    }
}

fn personal(scope: &AgendaQuery) -> CalendarEvidence {
    CalendarEvidence {
        source: Source::Personal,
        authentication_required: false,
        origin: CalendarOrigin::Local,
        status: Coverage::Complete,
        route: None,
        verified_at: Some(scope.now.datetime.timestamp()),
        ttl_seconds: None,
    }
}

fn parse(raw: &str) -> Result<NaiveDateTime, TaskError> {
    DateTime::parse_from_rfc3339(raw)
        .map(|at| at.naive_local())
        .map_err(|_| TaskError::InvalidReply)
}

fn times(periods: Vec<Interval>, label: &str) -> Result<Vec<Row>, TaskError> {
    periods
        .into_iter()
        .map(|period| {
            let start = parse(&period.start)?;
            Ok(Row::Calendar {
                name: label.into(),
                date: Some(start.date()),
                start: Some(start),
                end: Some(parse(&period.end)?),
                not_arranged: false,
            })
        })
        .collect()
}

fn class(item: Item, date: NaiveDate) -> Result<Row, TaskError> {
    let (start, end) = match item.timing {
        When::Period { start, end } => (Some(parse(&start)?), Some(parse(&end)?)),
        When::PartialPeriod { start, end } => (
            start.as_deref().map(parse).transpose()?,
            end.as_deref().map(parse).transpose()?,
        ),
        When::DateOnly { .. } => (None, None),
        When::Deadline { .. } | When::AllDay { .. } => return Err(TaskError::InvalidReply),
    };
    Ok(Row::Calendar {
        name: name(item.title.as_deref().unwrap_or_default()),
        date: Some(date),
        start,
        end,
        not_arranged: false,
    })
}
