//! 本机历史按账号保存，续聊句柄绑定接收方。
use super::{BridgeAiError, agent::types::BridgeAgentWriteState};
use crate::api::mirrors::{ConversationSummary, HistoryCardKind, HistoryCoverage, RecordingPoint};
use std::path::Path;
use ubaa_ai::{
    AiError, History, HistoryCard, HistoryCardKey, HistoryCardView, HistoryRow, HistorySession,
    HistoryTurn,
};

#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAiHistory {
    pub(super) inner: History,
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
    /// 历史库的撤销作用域与客户端独立，跨进程使用同一授权版本。
    pub async fn open_desktop(
        config_dir: String,
        account_id: String,
        directory: String,
        generation: i64,
    ) -> Result<Self, BridgeAiError> {
        task(move || {
            let generation = u64::try_from(generation).map_err(|_| AiError::Cancelled)?;
            let fence = ubaa_core::facade::AccountFence::new(generation)
                .with_desktop_authority(directory.into());
            let _permit = fence.acquire().map_err(|_| AiError::Cancelled)?;
            Ok(Self {
                inner: History::open(Path::new(&config_dir), &account_id)?
                    .with_account_fence(fence),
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
    pub async fn list(&self) -> Result<Vec<ConversationSummary>, BridgeAiError> {
        let db = self.inner.clone();
        task(move || db.list()).await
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
pub struct BridgeHistoryRow {
    pub subtitle: Option<String>,
    pub badge: Option<String>,
    pub recording: Option<RecordingPoint>,
    pub title: String,
    pub date: Option<String>,
    pub start: Option<BridgeAgendaTime>,
    pub end: Option<BridgeAgendaTime>,
    pub not_arranged: bool,
    pub remaining: Option<u32>,
    pub available: Option<bool>,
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
pub struct BridgeAiHistoryCard {
    pub kind: HistoryCardKind,
    pub fetched_at_ms: i64,
    pub rows: Vec<BridgeHistoryRow>,
    pub coverage: Option<HistoryCoverage>,
    pub linked: bool,
}
fn local_time(time: &BridgeAgendaTime) -> Option<NaiveDateTime> {
    chrono::DateTime::parse_from_rfc3339(&time.rfc3339)
        .ok()
        .map(|value| value.naive_local())
}
fn stored_read(card: BridgeAiHistoryCard) -> HistoryCard {
    HistoryCard::read(HistoryCardView {
        kind: card.kind,
        fetched_at_ms: card.fetched_at_ms,
        linked: false,
        coverage: card.coverage,
        rows: card
            .rows
            .into_iter()
            .map(|row| HistoryRow {
                title: row.title,
                recording: row.recording,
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
        Self {
            kind: view.kind,
            fetched_at_ms: view.fetched_at_ms,
            rows: view
                .rows
                .into_iter()
                .map(|row| BridgeHistoryRow {
                    recording: row.recording,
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
            coverage: view.coverage,
            linked: view.linked,
        }
    }
}
