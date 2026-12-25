//! 本机历史按账号保存，续聊句柄绑定接收方。
use super::{BridgeAiError, agent::types::BridgeAgentWriteState};
use std::path::Path;
use ubaa_ai::{
    AiError, History, HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView,
    HistoryCoverage, HistoryRow, HistorySession, HistoryTurn,
};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiHistory {
    pub(super) inner: History,
}

pub struct BridgeAiSummary {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    pub service: String,
}

pub struct BridgeAiPreview {
    pub revision: i64,
    pub messages: Vec<BridgeAiMessage>,
}

pub struct BridgeAiMessage {
    pub text: String,
    pub from_user: bool,
    pub cards: Vec<BridgeAiHistoryCard>,
}

pub(super) async fn task<T: Send + 'static>(
    action: impl FnOnce() -> Result<T, AiError> + Send + 'static,
) -> Result<T, BridgeAiError> {
    tokio::task::spawn_blocking(action)
        .await
        .map_err(|_| AiError::History)?
        .map_err(Into::into)
}

impl BridgeAiHistory {
    #[flutter_rust_bridge::frb(sync)]
    pub fn revoke(&self) {
        self.inner.account_fence().revoke();
    }

    /// # Errors
    /// 本机账号标识无效或历史库不可用。
    pub async fn open(config_dir: String, account_id: String) -> Result<Self, BridgeAiError> {
        task(move || {
            Ok(Self {
                inner: History::open(Path::new(&config_dir), &account_id)?,
            })
        })
        .await
    }

    /// # Errors
    /// 准备新对话失败。
    pub async fn create(&self, service: String, title: String) -> Result<String, BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.create(&service, &title)).await
    }

    /// # Errors
    /// 读取历史标题失败。
    pub async fn list(&self) -> Result<Vec<BridgeAiSummary>, BridgeAiError> {
        let db = self.inner.clone();
        task(move || {
            Ok(db
                .list()?
                .into_iter()
                .map(|row| BridgeAiSummary {
                    id: row.id,
                    service: row.service,
                    title: row.title,
                    updated_at_ms: row.updated_at_ms,
                })
                .collect())
        })
        .await
    }

    /// 搜索本账号的普通对话正文，不跨桥传递问答。
    /// # Errors
    /// 本机历史数据库不可用。
    pub async fn search_messages(&self, query: String) -> Result<Vec<String>, BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.search_messages(&query)).await
    }

    /// # Errors
    /// 对话不存在或无法读取。
    pub async fn messages(&self, id: String) -> Result<BridgeAiPreview, BridgeAiError> {
        let db = self.inner.clone();
        task(move || {
            let (revision, turns) = db.preview_cards(&id)?;
            let mut messages = Vec::with_capacity(turns.len() * 2);
            for turn in turns {
                messages.push(BridgeAiMessage {
                    text: turn.prompt,
                    from_user: true,
                    cards: vec![],
                });
                messages.push(BridgeAiMessage {
                    text: turn.answer,
                    from_user: false,
                    cards: turn.cards.into_iter().map(Into::into).collect(),
                });
            }
            Ok(BridgeAiPreview { revision, messages })
        })
        .await
    }

    /// # Errors
    /// 对话已删除或标题保存失败。
    pub async fn rename(&self, id: String, title: String) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.rename(&id, &title)).await
    }

    /// # Errors
    /// 无法删除指定对话。
    pub async fn delete(&self, id: String) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.delete(&id)).await
    }

    /// # Errors
    /// 清空当前账号的历史失败。
    pub async fn clear(&self) -> Result<(), BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.clear()).await
    }

    /// # Errors
    /// 历史归属或当前账号不匹配，或服务配置无效。
    pub fn begin_agent(
        &self,
        account: &str,
        service: &str,
        id: &str,
    ) -> Result<BridgeAgentHistoryTurn, BridgeAiError> {
        let turn = HistorySession::saved(
            &self.inner,
            account,
            id,
            service,
            self.inner.account_fence(),
        )?
        .begin()?;
        Ok(BridgeAgentHistoryTurn(std::sync::Mutex::new(Some(turn))))
    }
}

use crate::api::agenda::{
    BridgeAgendaStore,
    models::{BridgeAgendaItem, BridgeAgendaTime},
};
use chrono::NaiveDateTime;
#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAgentHistoryTurn(pub(super) std::sync::Mutex<Option<HistoryTurn>>);
impl BridgeAgentHistoryTurn {
    /// # Errors
    /// 历史已变化或事项已失效。
    pub fn recheck(
        &self,
        key: BridgeAiHistoryCardKey,
        agenda: &BridgeAgendaStore,
    ) -> Result<BridgeAgendaItem, BridgeAiError> {
        let guard = self.0.lock().map_err(|_| AiError::History)?;
        Ok(guard
            .as_ref()
            .ok_or(AiError::History)?
            .recheck(key.into(), &agenda.store)?
            .into())
    }
    /// # Errors
    /// 对话被删除、换号或已保存本轮。
    pub fn finish(
        &self,
        prompt: &str,
        answer: &str,
        calls: u32,
        outcomes: Vec<BridgeAgentOutcome>,
        reads: Vec<BridgeAiHistoryCard>,
    ) -> Result<(), BridgeAiError> {
        let turn = self
            .0
            .lock()
            .map_err(|_| AiError::History)?
            .take()
            .ok_or(AiError::History)?;
        let now = chrono::Utc::now().timestamp_millis();
        let cards = reads
            .into_iter()
            .map(stored_read)
            .chain(outcomes.into_iter().map(
                |BridgeAgentOutcome {
                     action_label,
                     reason,
                     target,
                     state,
                 }| {
                    use BridgeAgentWriteState as State;
                    let label = match state {
                        State::Failed => "办理失败",
                        State::Declined => "已拒绝办理",
                        State::Uncertain => "结果未知，请勿重复提交，可前往原页或通过查询确认",
                        State::Succeeded => "已核实生效",
                    };
                    HistoryCard::summary(
                        HistoryCardKind::Operation,
                        HistoryRow {
                            title: if action_label.trim().is_empty() {
                                format!("{label} · {target}")
                            } else {
                                format!("{label} · {action_label} · {target}")
                            },
                            subtitle: reason
                                .as_deref()
                                .map(str::trim)
                                .filter(|text| !text.is_empty())
                                .map(str::to_owned),
                            ..HistoryRow::default()
                        },
                        now,
                    )
                },
            ))
            .collect();
        Ok(turn.finish(prompt, answer, calls as usize, cards)?)
    }
}
pub(super) fn time(value: NaiveDateTime) -> BridgeAgendaTime {
    BridgeAgendaTime {
        rfc3339: value.format("%Y-%m-%dT%H:%M:%S+08:00").to_string(),
        timezone: "Asia/Shanghai".into(),
    }
}
pub enum BridgeHistoryCoverage {
    Complete,
    Partial,
    Stale,
    Failed,
    Unsupported,
}
pub struct BridgeHistoryRow {
    pub subtitle: Option<String>,
    pub badge: Option<String>,
    pub recording: Option<BridgeRecordingPoint>,
    pub title: String,
    pub date: Option<String>,
    pub start: Option<BridgeAgendaTime>,
    pub end: Option<BridgeAgendaTime>,
    pub not_arranged: bool,
    pub remaining: Option<u32>,
    pub available: Option<bool>,
}
pub struct BridgeRecordingPoint {
    pub kcid: String,
    pub course_id: String,
    pub sub_id: String,
    pub seconds: u32,
}
pub struct BridgeAgentOutcome {
    pub action_label: String,
    pub reason: Option<String>,
    pub target: String,
    pub state: BridgeAgentWriteState,
}
pub struct BridgeAiHistoryCardKey {
    pub revision: i64,
    pub turn: u32,
    pub card: u32,
}
impl From<BridgeAiHistoryCardKey> for HistoryCardKey {
    fn from(key: BridgeAiHistoryCardKey) -> Self {
        Self {
            revision: key.revision,
            turn: key.turn as usize,
            card: key.card as usize,
        }
    }
}
pub enum BridgeAiHistoryCardKind {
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
pub struct BridgeAiHistoryCard {
    pub kind: BridgeAiHistoryCardKind,
    pub fetched_at_ms: i64,
    pub rows: Vec<BridgeHistoryRow>,
    pub coverage: Option<BridgeHistoryCoverage>,
    pub linked: bool,
}
fn local_time(time: &BridgeAgendaTime) -> Option<NaiveDateTime> {
    chrono::DateTime::parse_from_rfc3339(&time.rfc3339)
        .ok()
        .map(|value| value.naive_local())
}
fn stored_read(card: BridgeAiHistoryCard) -> HistoryCard {
    use BridgeAiHistoryCardKind as Kind;
    HistoryCard::read(HistoryCardView {
        kind: match card.kind {
            Kind::Exams => HistoryCardKind::Exams,
            Kind::Schedule => HistoryCardKind::Schedule,
            Kind::Busy => HistoryCardKind::Busy,
            Kind::Free => HistoryCardKind::Free,
            Kind::Loans => HistoryCardKind::Loans,
            Kind::Venues => HistoryCardKind::Venues,
            Kind::Renewed => HistoryCardKind::Renewed,
            Kind::Reserved => HistoryCardKind::Reserved,
            Kind::Todo => HistoryCardKind::Todo,
            Kind::Event => HistoryCardKind::Event,
            Kind::Operation => HistoryCardKind::Operation,
            Kind::Academic => HistoryCardKind::Academic,
            Kind::Grades => HistoryCardKind::Grades,
            Kind::Boya => HistoryCardKind::Boya,
            Kind::Evaluations => HistoryCardKind::Evaluations,
            Kind::Recording => HistoryCardKind::Recording,
            Kind::Assignments => HistoryCardKind::Assignments,
            Kind::Classrooms => HistoryCardKind::Classrooms,
            Kind::Seats => HistoryCardKind::Seats,
            Kind::Bookings => HistoryCardKind::Bookings,
        },
        fetched_at_ms: card.fetched_at_ms,
        linked: false,
        coverage: card.coverage.map(|status| match status {
            BridgeHistoryCoverage::Complete => HistoryCoverage::Complete,
            BridgeHistoryCoverage::Partial => HistoryCoverage::Partial,
            BridgeHistoryCoverage::Stale => HistoryCoverage::Stale,
            BridgeHistoryCoverage::Failed => HistoryCoverage::Failed,
            BridgeHistoryCoverage::Unsupported => HistoryCoverage::Unsupported,
        }),
        rows: card
            .rows
            .into_iter()
            .map(|row| HistoryRow {
                title: row.title,
                recording: row.recording.map(|point| ubaa_ai::RecordingPoint {
                    kcid: point.kcid,
                    course_id: point.course_id,
                    sub_id: point.sub_id,
                    seconds: point.seconds,
                }),
                subtitle: row.subtitle,
                badge: row.badge,
                date: row.date.and_then(|value| value.parse().ok()),
                start: row.start.as_ref().and_then(local_time),
                end: row.end.as_ref().and_then(local_time),
                remaining: row.remaining,
                available: row.available,
                not_arranged: row.not_arranged,
            })
            .collect(),
    })
}
impl From<HistoryCardView> for BridgeAiHistoryCard {
    fn from(view: HistoryCardView) -> Self {
        use BridgeAiHistoryCardKind as Kind;
        Self {
            kind: match view.kind {
                HistoryCardKind::Exams => Kind::Exams,
                HistoryCardKind::Schedule => Kind::Schedule,
                HistoryCardKind::Busy => Kind::Busy,
                HistoryCardKind::Free => Kind::Free,
                HistoryCardKind::Loans => Kind::Loans,
                HistoryCardKind::Venues => Kind::Venues,
                HistoryCardKind::Renewed => Kind::Renewed,
                HistoryCardKind::Reserved => Kind::Reserved,
                HistoryCardKind::Todo => Kind::Todo,
                HistoryCardKind::Event => Kind::Event,
                HistoryCardKind::Academic => Kind::Academic,
                HistoryCardKind::Grades => Kind::Grades,
                HistoryCardKind::Boya => Kind::Boya,
                HistoryCardKind::Evaluations => Kind::Evaluations,
                HistoryCardKind::Recording => Kind::Recording,
                HistoryCardKind::Assignments => Kind::Assignments,
                HistoryCardKind::Classrooms => Kind::Classrooms,
                HistoryCardKind::Seats => Kind::Seats,
                HistoryCardKind::Bookings => Kind::Bookings,
                HistoryCardKind::Operation => Kind::Operation,
            },
            fetched_at_ms: view.fetched_at_ms,
            rows: view
                .rows
                .into_iter()
                .map(|row| BridgeHistoryRow {
                    recording: row.recording.map(|point| BridgeRecordingPoint {
                        kcid: point.kcid,
                        course_id: point.course_id,
                        sub_id: point.sub_id,
                        seconds: point.seconds,
                    }),
                    title: row.title,
                    subtitle: row.subtitle,
                    badge: row.badge,
                    date: row.date.map(|d| d.to_string()),
                    start: row.start.map(time),
                    end: row.end.map(time),
                    available: row.available,
                    remaining: row.remaining,
                    not_arranged: row.not_arranged,
                })
                .collect(),
            coverage: view.coverage.map(|v| match v {
                HistoryCoverage::Complete => BridgeHistoryCoverage::Complete,
                HistoryCoverage::Partial => BridgeHistoryCoverage::Partial,
                HistoryCoverage::Stale => BridgeHistoryCoverage::Stale,
                HistoryCoverage::Failed => BridgeHistoryCoverage::Failed,
                HistoryCoverage::Unsupported => BridgeHistoryCoverage::Unsupported,
            }),
            linked: view.linked,
        }
    }
}
