//! 历史卡片不携带旧短引用、许可、业务编号或已填写的表单。
use super::{
    BridgeAiConversation, BridgeAiError, BridgeAiTurn,
    project::time,
    types::{BridgeTaskAccess, BridgeTaskCoverage, BridgeTaskRead, BridgeTaskRow},
};
use crate::api::{
    agenda::{BridgeAgendaStore, models::BridgeAgendaItem},
    ai::Conversation,
};
use ubaa_ai::{
    AiError, HistoryCardKey, HistoryCardKind, HistoryCardView, HistoryCoverage, HistorySession,
    HistoryTurn,
    task::{ReadRequest, session::TaskAccess},
};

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
}
pub struct BridgeAiHistoryCard {
    pub kind: BridgeAiHistoryCardKind,
    pub fetched_at_ms: i64,
    pub rows: Vec<BridgeTaskRow>,
    pub coverage: Option<BridgeTaskCoverage>,
    pub refreshable: bool,
    pub linked: bool,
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
            },
            fetched_at_ms: view.fetched_at_ms,
            rows: view
                .rows
                .into_iter()
                .map(|row| BridgeTaskRow {
                    title: row.title,
                    date: row.date.map(|d| d.to_string()),
                    start: row.start.map(time),
                    end: row.end.map(time),
                    available: row.available,
                    remaining: row.remaining,
                    not_arranged: row.not_arranged,
                    ..BridgeTaskRow::default()
                })
                .collect(),
            coverage: view.coverage.map(|v| match v {
                HistoryCoverage::Complete => BridgeTaskCoverage::Complete,
                HistoryCoverage::Partial => BridgeTaskCoverage::Partial,
                HistoryCoverage::Stale => BridgeTaskCoverage::Stale,
                HistoryCoverage::Failed => BridgeTaskCoverage::Failed,
                HistoryCoverage::Unsupported => BridgeTaskCoverage::Unsupported,
            }),
            refreshable: view.refreshable,
            linked: view.linked,
        }
    }
}

impl BridgeAiTurn {
    pub(super) fn task_history(
        &self,
        page: &BridgeAiConversation,
        current: &TaskAccess,
    ) -> Result<HistoryTurn, AiError> {
        self.active_task()?;
        if !current.access.enabled {
            return Err(AiError::Cancelled);
        }
        match &page.inner {
            Conversation::Saved {
                history,
                id,
                service,
            } => {
                if *service != current.service {
                    return Err(AiError::History);
                }
                HistorySession::saved(history, &current.account, id, service, &self.guard)?
            }
            Conversation::Temporary(page) => {
                HistorySession::on_page(page, &current.service, &self.guard)?
            }
        }
        .begin()
    }

    pub(super) fn history_read(
        &self,
        conversation: &BridgeAiConversation,
        current: &TaskAccess,
        key: BridgeAiHistoryCardKey,
    ) -> Result<(HistoryTurn, ReadRequest), AiError> {
        let turn = self.task_history(conversation, current)?;
        let query = turn.refresh(key.into())?;
        Ok((turn, ReadRequest { id: 0, query }))
    }

    /// 仅还原查询条件；原授权不随卡片恢复。
    /// # Errors
    /// 账号、历史修订或卡片不匹配。
    pub fn history_card_query(
        &self,
        conversation: &BridgeAiConversation,
        access: BridgeTaskAccess,
        key: BridgeAiHistoryCardKey,
    ) -> Result<BridgeTaskRead, BridgeAiError> {
        let (_, request) = self.history_read(conversation, &access.current(true), key)?;
        Ok(BridgeTaskRead::from(&request))
    }

    /// # Errors
    /// 账号、权限、卡片或所关联的事项版本已经变化。
    pub fn recheck_history_item(
        &self,
        conversation: &BridgeAiConversation,
        access: BridgeTaskAccess,
        key: BridgeAiHistoryCardKey,
        agenda: &BridgeAgendaStore,
    ) -> Result<BridgeAgendaItem, BridgeAiError> {
        let current = access.current(true);
        if !current
            .categories
            .contains(&ubaa_ai::task::session::Category::Agenda)
        {
            return Err(AiError::Cancelled.into());
        }
        let turn = self.task_history(conversation, &current)?;
        Ok(turn.recheck(key.into(), &agenda.store)?.into())
    }
}
