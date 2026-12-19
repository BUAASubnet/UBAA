//! 任务只持有本轮快照和修订号，不跨模型或宿主调用持锁。
use super::{
    AiError, History, HistoryCard, HistoryCardKey,
    cards::{LocalMeta, StoredCard},
    input, session,
};

use rusqlite::params;
use ubaa_core::facade::{AgendaItem, AgendaStore, SharedAccountGuard};

#[derive(Clone)]
pub struct HistorySession {
    db: History,
    id: String,
    alias: String,
    service: String,
    guard: SharedAccountGuard,
}

pub struct HistoryTurn {
    session: HistorySession,
    window: session::Window,
    // 本轮实际接触的正文与窗口继承的限制分开，避免把污染无限传给后续轮次。
    external: bool,
}

impl HistorySession {
    /// 绑定已核实的账号别名及接收方。每轮开始时读取会话版本。
    /// # Errors
    /// 当前账号无效、历史库归属不符或服务 ID 无效。
    pub fn saved(
        db: &History,
        alias: &str,
        id: &str,
        service: &str,
        guard: &SharedAccountGuard,
    ) -> Result<Self, AiError> {
        validate(service, guard)?;
        let owner = db.account_alias()?;
        if !owner.eq_ignore_ascii_case(alias) {
            return Err(AiError::History);
        }
        Ok(Self {
            db: db.clone(),
            id: id.into(),
            alias: owner,
            service: service.into(),
            guard: guard.clone(),
        })
    }
    /// 读取最近十轮安全问答，连同外部正文标记。
    /// # Errors
    /// 账号、服务或会话失效。
    pub fn begin(&self) -> Result<HistoryTurn, AiError> {
        let window = self
            .guard
            .with_current(|| self.db.snapshot(&self.id, &self.service))
            .map_err(|_| AiError::Cancelled)??;
        Ok(HistoryTurn {
            session: self.clone(),
            window,
            external: false,
        })
    }
}
fn validate(service: &str, guard: &SharedAccountGuard) -> Result<(), AiError> {
    guard.check().map_err(|_| AiError::Cancelled)?;
    super::validate_service(service)
}

impl HistoryTurn {
    #[must_use]
    pub fn revision(&self) -> i64 {
        self.window.revision
    }
    #[must_use]
    pub fn tainted(&self) -> bool {
        self.external || self.window.tainted
    }
    pub fn taint(&mut self) {
        self.external = true;
    }
    #[must_use]
    pub fn matches(&self, account: &str, conversation: &str) -> bool {
        self.session.alias.eq_ignore_ascii_case(account) && self.session.id == conversation
    }
    /// 每次恢复及发起下一步前检查，避免旧任务覆盖新问答。
    /// # Errors
    /// 账号已撤销、对话被删除或已有其他轮次保存。
    pub fn check(&self) -> Result<(), AiError> {
        self.session.guard.check().map_err(|_| AiError::Cancelled)?;
        self.session
            .db
            .check_turn(&self.session.id, self.revision())
    }
    /// 只保存安全问答和本机摘要。业务回执应先交付，记账失败不能重做业务。
    /// # Errors
    /// 账号或版本已变、对话已删除或历史写入失败。
    pub fn finish(
        self,
        prompt: &str,
        answer: &str,
        model_calls: usize,
        cards: Vec<HistoryCard>,
    ) -> Result<(), AiError> {
        let external = self.external || input::pasted_body(prompt);
        let revision = self.revision();
        self.session
            .guard
            .with_current(|| {
                self.session.db.save(
                    &self.session.id,
                    &self.session.service,
                    revision,
                    (prompt, answer),
                    model_calls,
                    &LocalMeta {
                        external,
                        cards: cards.into_iter().map(|c| c.0).collect(),
                    },
                )
            })
            .map_err(|_| AiError::Cancelled)?
    }

    fn card(&self, key: HistoryCardKey) -> Result<StoredCard, AiError> {
        let db = &self.session.db;
        let id = &self.session.id;
        if key.revision != self.revision() {
            return Err(AiError::History);
        }
        self.check()?;
        let turn = i64::try_from(key.turn).map_err(|_| AiError::History)?;
        let meta: String = db.db()?.conn.query_row(
            "SELECT t.local_meta FROM turns t JOIN conversations c ON c.id=t.conversation
             WHERE c.id=?1 AND c.revision=?2 ORDER BY t.seq LIMIT 1 OFFSET ?3",
            params![id, key.revision, turn],
            |r| r.get(0),
        )?;
        LocalMeta::decode(&meta)?
            .cards
            .into_iter()
            .nth(key.card)
            .ok_or(AiError::History)
    }
    #[must_use]
    pub fn exchanges(&self) -> Vec<(String, String)> {
        self.window.pairs.clone()
    }
    /// 根据历史回执读取仍为同一版本的本机事项，不按标题寻找替代项。
    /// # Errors
    /// 账号、关联、事项或版本失效。
    pub fn recheck(&self, key: HistoryCardKey, store: &AgendaStore) -> Result<AgendaItem, AiError> {
        let alias = &self.session.alias;
        let link = self.card(key)?.link.ok_or(AiError::History)?;
        let current = store
            .get_versioned(alias, link.id)
            .map_err(|_| AiError::History)?
            .filter(|row| link.matches(row))
            .ok_or(AiError::History)?;
        self.check()?;
        Ok(current.item)
    }
}
