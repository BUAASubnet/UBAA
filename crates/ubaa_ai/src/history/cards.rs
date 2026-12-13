//! 历史卡片只投影核实过的展示字段，查询条件与事项版本仅供本机复查。
use super::{AiError, History, input};
use crate::task::{self, CalendarKind, Coverage, ReadQuery, Row, VerifiedReceipt, host::ReadCard};
use chrono::{NaiveDate, NaiveDateTime};
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{AgendaEditScope, AgendaKind, AgendaSyncItem, AgendaTime};
use uuid::Uuid;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct HistoryCardKey {
    pub revision: i64,
    pub turn: usize,
    pub card: usize,
}

#[derive(Debug, PartialEq, Eq)]
pub struct HistoryEntry {
    pub prompt: String,
    pub answer: String,
    pub cards: Vec<HistoryCardView>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum HistoryCardKind {
    Exams,
    Schedule,
    Busy,
    Free,
    Loans,
    Venues,
    Renewed,
    Reserved,
    Todo,
    Event,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum HistoryCoverage {
    Complete,
    Partial,
    Stale,
    Failed,
    Unsupported,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct HistoryRow {
    pub title: String,
    pub date: Option<NaiveDate>,
    pub start: Option<NaiveDateTime>,
    pub end: Option<NaiveDateTime>,
    pub available: Option<bool>,
    pub remaining: Option<u32>,
    pub not_arranged: bool,
}

#[derive(Debug, PartialEq, Eq)]
pub struct HistoryCardView {
    pub kind: HistoryCardKind,
    pub fetched_at_ms: i64,
    pub rows: Vec<HistoryRow>,
    pub coverage: Option<HistoryCoverage>,
    pub refreshable: bool,
    pub linked: bool,
}

#[derive(Serialize, Deserialize)]
pub(super) struct LocalMeta {
    pub external: bool,
    pub cards: Vec<StoredCard>,
}
impl LocalMeta {
    // 旧库和云端原件缺少本机来源信息。
    pub fn legacy() -> Self {
        Self {
            external: true,
            cards: vec![],
        }
    }
    pub fn decode(value: Option<&str>) -> Result<Self, AiError> {
        value.map_or_else(
            || Ok(Self::legacy()),
            |s| serde_json::from_str(s).map_err(|_| AiError::History),
        )
    }
}

/// 只能从核实的初读或成功回执构造，不能用模型输出反序列化。
pub struct HistoryCard(pub(super) StoredCard);

#[derive(Serialize, Deserialize)]
pub(super) struct StoredCard {
    kind: HistoryCardKind,
    fetched_at_ms: i64,
    rows: Vec<HistoryRow>,
    coverage: Option<HistoryCoverage>,
    date: Option<NaiveDate>,
    campus: Option<String>,
    pub link: Option<Link>,
}

#[derive(Serialize, Deserialize)]
pub(super) struct Link {
    pub id: Uuid,
    updated_at: AgendaTime,
    device_id: Uuid,
    sequence: u64,
    scope: Scope,
    at: Option<AgendaTime>,
}
#[derive(Serialize, Deserialize)]
enum Scope {
    This,
    ThisAndFuture,
    All,
}
impl Link {
    pub fn matches(&self, actual: &AgendaSyncItem) -> bool {
        self.id == actual.item.id
            && actual.item.deleted_at.is_none()
            && self.updated_at == actual.item.updated_at
            && self.device_id == actual.device_id
            && self.sequence == actual.sequence
    }
    pub fn scope(&self) -> (AgendaEditScope, Option<AgendaTime>) {
        let scope = match self.scope {
            Scope::This => AgendaEditScope::This,
            Scope::ThisAndFuture => AgendaEditScope::ThisAndFuture,
            Scope::All => AgendaEditScope::All,
        };
        (scope, self.at)
    }
}

fn label(text: &str) -> String {
    input::history_text(text)
        .chars()
        .filter(|c| !c.is_control())
        .take(96)
        .collect()
}
impl HistoryCard {
    /// 保留独立名称和结构化字段，不保存工具序号、条目引用或限制原文。
    #[must_use]
    pub fn read(card: &ReadCard, fetched_at_ms: i64) -> Self {
        let (kind, date, campus) = match &card.source {
            ReadQuery::Calendar { kind, date } => {
                let kind = match kind {
                    CalendarKind::Exams => HistoryCardKind::Exams,
                    CalendarKind::Schedule => HistoryCardKind::Schedule,
                    CalendarKind::Busy => HistoryCardKind::Busy,
                    CalendarKind::Free => HistoryCardKind::Free,
                };
                (kind, *date, None)
            }
            ReadQuery::Loans => (HistoryCardKind::Loans, None, None),
            ReadQuery::Venues { date, campus } => (
                HistoryCardKind::Venues,
                Some(*date),
                campus.as_deref().map(label),
            ),
        };
        let coverage = match card.data.status {
            Coverage::Complete => HistoryCoverage::Complete,
            Coverage::Partial => HistoryCoverage::Partial,
            Coverage::Stale => HistoryCoverage::Stale,
            Coverage::Failed => HistoryCoverage::Failed,
            Coverage::Unsupported => HistoryCoverage::Unsupported,
        };
        let rows = card
            .data
            .rows
            .iter()
            .map(|row| match row {
                Row::Calendar {
                    name,
                    date,
                    start,
                    end,
                    not_arranged,
                } => HistoryRow {
                    title: label(name),
                    date: *date,
                    start: *start,
                    end: *end,
                    not_arranged: *not_arranged,
                    ..HistoryRow::default()
                },
                Row::Loan {
                    title,
                    due_date,
                    can_renew_times,
                    ..
                } => HistoryRow {
                    title: label(title),
                    date: *due_date,
                    remaining: *can_renew_times,
                    ..HistoryRow::default()
                },
                Row::Venue {
                    levels,
                    start,
                    end,
                    available,
                    restriction,
                    ..
                } => HistoryRow {
                    title: label(&levels.join(" · ")),
                    start: Some(*start),
                    end: Some(*end),
                    available: restriction.is_none().then_some(*available),
                    ..HistoryRow::default()
                },
            })
            .collect();
        Self(StoredCard {
            kind,
            fetched_at_ms,
            rows,
            coverage: Some(coverage),
            date,
            campus,
            link: None,
        })
    }

    /// 收据不携带任务内短引用，也不推断原学校对象。
    #[must_use]
    pub fn receipt(value: &VerifiedReceipt, fetched_at_ms: i64) -> Self {
        let (kind, row) = match value {
            VerifiedReceipt::Renewed { due_date, .. } => (
                HistoryCardKind::Renewed,
                HistoryRow {
                    title: "已续借".into(),
                    date: *due_date,
                    ..HistoryRow::default()
                },
            ),
            VerifiedReceipt::Reserved { start, end, .. } => (
                HistoryCardKind::Reserved,
                HistoryRow {
                    title: "预约已成立".into(),
                    start: Some(*start),
                    end: Some(*end),
                    ..HistoryRow::default()
                },
            ),
            VerifiedReceipt::Created { kind } => (
                match kind {
                    task::AgendaKind::Todo => HistoryCardKind::Todo,
                    task::AgendaKind::Event => HistoryCardKind::Event,
                },
                HistoryRow {
                    title: "已创建".into(),
                    ..HistoryRow::default()
                },
            ),
        };
        Self(StoredCard {
            kind,
            fetched_at_ms,
            rows: vec![row],
            coverage: None,
            date: None,
            campus: None,
            link: None,
        })
    }

    pub(super) fn agenda(
        actual: &AgendaSyncItem,
        scope: AgendaEditScope,
        at: Option<AgendaTime>,
        fetched_at_ms: i64,
    ) -> Result<Self, AiError> {
        let item = &actual.item;
        if item.deleted_at.is_some()
            || (scope != AgendaEditScope::All && (at.is_none() || item.rrule.is_none()))
        {
            return Err(AiError::History);
        }
        let scope = match scope {
            AgendaEditScope::All => Scope::All,
            AgendaEditScope::This => Scope::This,
            AgendaEditScope::ThisAndFuture => Scope::ThisAndFuture,
        };
        let link = Link {
            id: item.id,
            updated_at: item.updated_at,
            device_id: actual.device_id,
            sequence: actual.sequence,
            scope,
            at,
        };
        // 仅此次可能已改名或移到另一天。以原发生键定位，按实际时间展开。
        let occurrence;
        let content = if matches!(link.scope, Scope::This) {
            let at = at.ok_or(AiError::History)?;
            let key = at.recurrence_id();
            let day = item
                .overrides
                .get(&key)
                .and_then(ubaa_core::facade::AgendaContent::anchor)
                .unwrap_or(at)
                .datetime
                .date_naive();
            occurrence = ubaa_core::facade::expand_agenda(
                item,
                day,
                day.succ_opt().ok_or(AiError::History)?,
            )
            .map_err(|_| AiError::History)?
            .into_iter()
            .find(|row| row.recurrence_id == key)
            .ok_or(AiError::History)?;
            &occurrence.content
        } else {
            &item.content
        };
        let kind = match content.kind {
            AgendaKind::Event => HistoryCardKind::Event,
            AgendaKind::Task => HistoryCardKind::Todo,
        };
        let row = HistoryRow {
            title: label(&content.title),
            start: content.anchor().map(|t| t.datetime.naive_local()),
            end: content.end.map(|t| t.datetime.naive_local()),
            ..HistoryRow::default()
        };
        Ok(Self(StoredCard {
            kind,
            fetched_at_ms,
            rows: vec![row],
            coverage: None,
            date: None,
            campus: None,
            link: Some(link),
        }))
    }
}
impl StoredCard {
    pub fn query(&self) -> Option<ReadQuery> {
        let kind = match self.kind {
            HistoryCardKind::Exams => CalendarKind::Exams,
            HistoryCardKind::Schedule => CalendarKind::Schedule,
            HistoryCardKind::Busy => CalendarKind::Busy,
            HistoryCardKind::Free => CalendarKind::Free,
            HistoryCardKind::Loans => return Some(ReadQuery::Loans),
            HistoryCardKind::Venues => {
                return Some(ReadQuery::Venues {
                    date: self.date?,
                    campus: self.campus.clone(),
                });
            }
            HistoryCardKind::Renewed
            | HistoryCardKind::Reserved
            | HistoryCardKind::Todo
            | HistoryCardKind::Event => return None,
        };
        Some(ReadQuery::Calendar {
            kind,
            date: self.date,
        })
    }
    fn view(self) -> HistoryCardView {
        HistoryCardView {
            kind: self.kind,
            fetched_at_ms: self.fetched_at_ms,
            refreshable: self.query().is_some(),
            linked: self.link.is_some(),
            rows: self.rows,
            coverage: self.coverage,
        }
    }
}

impl History {
    /// 一次读取本机展示内容和授权修订号，不把本机关联交给界面。
    /// # Errors
    /// 对话不存在或无法读取。
    pub fn preview_cards(&self, id: &str) -> Result<(i64, Vec<HistoryEntry>), AiError> {
        let mut db = self.db()?;
        if db.drafts.contains_key(id) {
            return Ok((0, vec![]));
        }
        let tx = db.conn.transaction()?;
        let rev = tx.query_row(
            "SELECT revision FROM conversations WHERE id=?1",
            [id],
            |r| r.get(0),
        )?;
        let mut entries = Vec::new();
        {
            let mut stmt = tx.prepare(
                "SELECT prompt,answer,local_meta FROM turns WHERE conversation=?1 ORDER BY seq",
            )?;
            let mut rows = stmt.query([id])?;
            while let Some(row) = rows.next()? {
                let meta = LocalMeta::decode(row.get::<_, Option<String>>(2)?.as_deref())?;
                entries.push(HistoryEntry {
                    prompt: row.get(0)?,
                    answer: row.get(1)?,
                    cards: meta.cards.into_iter().map(StoredCard::view).collect(),
                });
            }
        }
        tx.commit()?;
        Ok((rev, entries))
    }
}
