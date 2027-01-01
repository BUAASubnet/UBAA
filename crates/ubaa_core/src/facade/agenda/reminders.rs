//! 复用日程的学期、周期、重复规则和本地完成状态。提醒不携带写入资格。
use super::{
    AgendaQuery, AgendaStore, CachePayload, CacheQuery, CacheResult, CacheScope, OfflineCache,
    ReadonlyFeature, SCHOOL_SOURCES,
};
use crate::agenda::projection::{parse_date, parse_time};
use crate::domain::agenda::{AgendaEntryItem, AgendaNavigation, AgendaTime, AgendaTiming};
use ReminderSource as S;
use uuid::Uuid;

#[derive(Clone, Copy, Debug, Eq, PartialEq, Ord, PartialOrd)]
pub enum ReminderSource {
    Schedule,
    Exam,
    Custom,
    Spoc,
    Judge,
    Bykc,
    BeijingCgyy,
    HangzhouCgyy,
    LibBookBookings,
    LibraryLoans,
    Ygdk,
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ReminderChannel {
    ScheduleExam,
    AgendaDdl,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum ReminderTarget {
    School(AgendaNavigation),
    Local {
        item_id: Uuid,
        recurrence_id: String,
    },
    Seat {
        booking_id: String,
    },
    Loan {
        loan_id: String,
    },
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct LocalReminderItem {
    pub id: String,
    pub source: ReminderSource,
    pub title: String,
    pub body: String,
    pub location: Option<String>,
    pub event_at: AgendaTime,
    pub target: ReminderTarget,
}
impl LocalReminderItem {
    #[must_use]
    pub const fn channel(&self) -> ReminderChannel {
        match self.source {
            ReminderSource::Schedule | ReminderSource::Exam => ReminderChannel::ScheduleExam,
            _ => ReminderChannel::AgendaDdl,
        }
    }
}

fn entry_reminder(entry: crate::domain::agenda::AgendaEntry) -> Option<LocalReminderItem> {
    if entry.completed || entry.hidden {
        return None;
    }
    let event_at = match entry.timing() {
        AgendaTiming::Period { start, .. } => start?,
        timing => timing.sort_time()?,
    };

    match entry.item {
        AgendaEntryItem::Local(v) => Some(LocalReminderItem {
            id: format!("agenda:{}:{}", v.item_id, v.recurrence_id),
            source: S::Custom,
            title: v.content.title,
            body: v.content.notes.unwrap_or_default(),
            location: v.content.location,
            event_at,
            target: ReminderTarget::Local {
                item_id: v.item_id,
                recurrence_id: v.recurrence_id,
            },
        }),
        AgendaEntryItem::School(v) => {
            let source = match v.navigation {
                AgendaNavigation::Schedule { .. } => S::Schedule,
                AgendaNavigation::Exam { .. } => S::Exam,
                AgendaNavigation::Spoc { .. } => S::Spoc,
                AgendaNavigation::Judge { .. } => S::Judge,
                AgendaNavigation::Bykc { .. } => S::Bykc,
                AgendaNavigation::Cgyy { .. } if v.home_todo => S::BeijingCgyy,
                AgendaNavigation::HangzhouCgyy { .. } if v.home_todo => S::HangzhouCgyy,
                AgendaNavigation::Ygdk => S::Ygdk,
                _ => return None,
            };
            Some(LocalReminderItem {
                id: if matches!(source, S::BeijingCgyy | S::HangzhouCgyy) {
                    v.key.upstream_id
                } else {
                    format!("{}:{}", v.key.source, v.key.upstream_id)
                },
                source,
                title: v.title,
                body: entry.note.unwrap_or(v.subtitle),
                location: v.location,
                event_at,
                target: ReminderTarget::School(v.navigation),
            })
        }
    }
}
impl OfflineCache {
    /// 从当前账号的完整本地数据投影指定日期区间内尚未开始或到期的提醒。
    /// # Errors
    /// 账号不符、时间范围无效或本地数据不可读。
    pub fn project_reminders(
        &self,
        agenda: &AgendaStore,
        q: &AgendaQuery,
    ) -> CacheResult<Vec<LocalReminderItem>> {
        let sources: Vec<_> = SCHOOL_SOURCES
            .iter()
            .copied()
            .filter(|v| *v != ReadonlyFeature::Signin)
            .collect();
        let mut result: Vec<_> = self
            .query_agenda_sources(agenda, q, &sources)?
            .entries
            .into_iter()
            .filter_map(entry_reminder)
            .collect();
        self.repository(|repo| {
            repo.read_in_tx(|batch| {
                let now = q.now.datetime.timestamp();
                let scope = CacheScope {
                    route: q.route,
                    query: CacheQuery::LibraryLoans,
                };
                if let Some(CachePayload::LibraryLoans(data)) =
                    batch.read(&scope, now)?.map(|r| r.payload)
                {
                    for loan in data.entries {
                        let Some(day) = loan.due_day() else { continue };
                        // 仅提供日期的借阅按校园日末提醒。
                        let Some(event_at) = parse_time(loan.due_date.as_deref(), None)
                            .or_else(|| parse_time(Some("23:59:59"), Some(day)))
                        else {
                            continue;
                        };
                        result.push(LocalReminderItem {
                            id: format!("loan:{}", loan.id),
                            source: ReminderSource::LibraryLoans,
                            title: loan.title,
                            body: "图书应还".into(),
                            location: loan.location,
                            event_at,
                            target: ReminderTarget::Loan { loan_id: loan.id },
                        });
                    }
                }
                let mut pages = Vec::new();
                for scope in batch.booking_scopes(q.route)? {
                    if let Some(record) = batch.read(&scope, now)?
                        && let CachePayload::LibBookBookings(data) = record.payload
                    {
                        pages.push((record.fetched_at, data));
                    }
                }
                // 同秒观测沿用 rowid 倒序，页面访问时间不改变预约的最新状态。
                pages.sort_by_key(|(at, _)| std::cmp::Reverse(*at));
                let mut seen_bookings = std::collections::BTreeSet::new();
                for (_, data) in pages {
                    for b in data.bookings {
                        if b.id.is_empty()
                            || !seen_bookings.insert(b.id.clone())
                            || b.status != Some(1)
                        {
                            continue;
                        }
                        let Some(event_at) = parse_time(Some(&b.begin_time), parse_date(&b.day))
                        else {
                            continue;
                        };
                        result.push(LocalReminderItem {
                            id: format!("seat:{}", b.id),
                            source: ReminderSource::LibBookBookings,
                            title: format!("图书馆座位 {}", b.seat_no),
                            body: b.area_name,
                            location: Some(b.name_merge),
                            event_at,
                            target: ReminderTarget::Seat { booking_id: b.id },
                        });
                    }
                }
                Ok(())
            })
        })?;
        let mut seen = std::collections::BTreeSet::new();
        result.retain(|item| {
            let date = item.event_at.datetime.date_naive();
            item.event_at > q.now && date >= q.from && date < q.to && seen.insert(item.id.clone())
        });
        result.sort_by(|a, b| (a.event_at, &a.id).cmp(&(b.event_at, &b.id)));
        Ok(result)
    }
}
