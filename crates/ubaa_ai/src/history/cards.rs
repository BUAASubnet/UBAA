//! 历史卡片只投影核实过的展示字段，查询条件与事项版本仅供本机复查。
use super::{AiError, History, input};
use chrono::{NaiveDate, NaiveDateTime};
use serde::{Deserialize, Serialize};
#[cfg(test)]
use ubaa_core::facade::{AgendaEditScope, AgendaKind};
use ubaa_core::facade::{AgendaSyncItem, AgendaTime};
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
    Operation,
    Academic,
    Grades,
    Boya,
    Evaluations,
    Recording,
    Assignments,
    Classrooms,
    Seats,
    Bookings,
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
    pub recording: Option<RecordingPoint>,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub subtitle: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge: Option<String>,
    pub date: Option<NaiveDate>,
    pub start: Option<NaiveDateTime>,
    pub end: Option<NaiveDateTime>,
    pub available: Option<bool>,
    pub remaining: Option<u32>,
    pub not_arranged: bool,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct RecordingPoint {
    pub kcid: String,
    pub course_id: String,
    pub sub_id: String,
    pub seconds: u32,
}

#[derive(Debug, PartialEq, Eq)]
pub struct HistoryCardView {
    pub kind: HistoryCardKind,
    pub fetched_at_ms: i64,
    pub rows: Vec<HistoryRow>,
    pub coverage: Option<HistoryCoverage>,
    pub linked: bool,
}

#[derive(Serialize, Deserialize)]
pub(super) struct LocalMeta {
    pub cards: Vec<StoredCard>,
}
impl LocalMeta {
    pub fn decode(value: &str) -> Result<Self, AiError> {
        serde_json::from_str(value).map_err(|_| AiError::History)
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
}

fn label(text: &str) -> String {
    if text.contains("://") {
        return "内容已隐藏".into();
    }
    input::history_text(text)
        .chars()
        .filter(|c| !c.is_control())
        .take(96)
        .collect()
}
impl HistoryCard {
    #[must_use]
    pub fn read(view: HistoryCardView) -> Self {
        let rows = view
            .rows
            .into_iter()
            .take(20)
            .map(|row| HistoryRow {
                title: label(&row.title),
                subtitle: row.subtitle.as_deref().map(label),
                badge: row.badge.as_deref().map(label),
                recording: row.recording.filter(|point| {
                    view.kind == HistoryCardKind::Recording
                        && !point.kcid.trim().is_empty()
                        && point.kcid.len() <= 128
                        && !point.kcid.contains("://")
                        && !point.kcid.chars().any(char::is_control)
                        && [&point.course_id, &point.sub_id].iter().all(|id| {
                            (1..=20).contains(&id.len())
                                && id.bytes().all(|byte| byte.is_ascii_digit())
                        })
                }),
                ..row
            })
            .collect();
        Self(StoredCard {
            kind: view.kind,
            fetched_at_ms: view.fetched_at_ms,
            rows,
            coverage: view.coverage,
            date: None,
            campus: None,
            link: None,
        })
    }
    #[must_use]
    pub fn summary(kind: HistoryCardKind, mut row: HistoryRow, fetched_at_ms: i64) -> Self {
        row.title = label(&row.title);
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
    #[cfg(test)]
    pub(crate) fn agenda(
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
    fn view(self) -> HistoryCardView {
        HistoryCardView {
            kind: self.kind,
            fetched_at_ms: self.fetched_at_ms,
            linked: self.link.is_some(),
            rows: self.rows,
            coverage: self.coverage,
        }
    }
}

impl History {
    /// 一次读取本机展示内容和会话修订号，不把本机关联交给界面。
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
                let meta = LocalMeta::decode(&row.get::<_, String>(2)?)?;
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
