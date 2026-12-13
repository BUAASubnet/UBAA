//! 任务只持有本轮快照和修订号，不跨模型或宿主调用持锁。
use super::{
    AiError, History, HistoryCard, HistoryCardKey,
    cards::{LocalMeta, StoredCard},
    input, session,
};
use crate::{TemporaryConversation, task::ReadQuery};
use rig_core::{completion::ToolDefinition, message::Message};
use rig_memory::Files;
use rusqlite::params;
use ubaa_core::facade::{AgendaEditScope, AgendaItem, AgendaStore, AgendaTime, SharedAccountGuard};

#[derive(Clone)]
enum Destination {
    Saved {
        db: History,
        id: String,
        alias: String,
    },
    Temporary(TemporaryConversation),
}

#[derive(Clone)]
pub struct HistorySession {
    destination: Destination,
    service: String,
    guard: SharedAccountGuard,
}

pub struct HistoryTurn {
    session: HistorySession,
    window: session::Window,
    // 本轮实际接触的正文与窗口继承的限制分开，避免把污染无限传给后续轮次。
    external: bool,
    once: bool,
}

/// 仅向任务引擎提供已裁剪的可见问答，不携带卡片和操作身份。
pub struct HistoryContext {
    pub(crate) messages: Vec<Message>,
    pub tainted: bool,
}

impl HistorySession {
    /// 绑定已核实的账号别名及接收方。每轮开始时再核对会话授权。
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
            destination: Destination::Saved {
                db: db.clone(),
                id: id.into(),
                alias: owner,
            },
            service: service.into(),
            guard: guard.clone(),
        })
    }
    /// 创建独立的临时页面，丢弃最后一个句柄时释放。
    /// # Errors
    /// 当前账号或服务无效。
    pub fn temporary(service: &str, guard: &SharedAccountGuard) -> Result<Self, AiError> {
        Self::on_page(&TemporaryConversation::default(), service, guard)
    }
    /// 共享同一临时页面。宿主更换账号、代次或服务时须换页。
    /// # Errors
    /// 旧账号已撤销、服务不匹配或临时页面不可读。
    pub fn on_page(
        page: &TemporaryConversation,
        service: &str,
        guard: &SharedAccountGuard,
    ) -> Result<Self, AiError> {
        validate(service, guard)?;
        match page.read_file("recipient") {
            Ok(value) if value == service.as_bytes() => (),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => page
                .write_file("recipient", service.as_bytes())
                .map_err(|_| AiError::History)?,
            Ok(_) | Err(_) => return Err(AiError::History),
        }
        Ok(Self {
            destination: Destination::Temporary(page.clone()),
            service: service.into(),
            guard: guard.clone(),
        })
    }
    /// 读取当前授权下的最近十轮安全问答，连同外部正文标记。
    /// # Errors
    /// 账号、服务或会话失效。
    pub fn begin(&self) -> Result<HistoryTurn, AiError> {
        let window = self
            .guard
            .with_current(|| match &self.destination {
                Destination::Saved { db, id, .. } => db.snapshot(id, &self.service),
                Destination::Temporary(page) => session::page_window(page),
            })
            .map_err(|_| AiError::Cancelled)??;
        Ok(HistoryTurn {
            session: self.clone(),
            window,
            external: false,
            once: false,
        })
    }
}
fn validate(service: &str, guard: &SharedAccountGuard) -> Result<(), AiError> {
    guard.check().map_err(|_| AiError::Cancelled)?;
    if service.trim().is_empty() || input::sensitive_input(service) {
        return Err(AiError::Configuration);
    }
    Ok(())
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
    pub(crate) fn matches(&self, account: &str, service: &str) -> bool {
        self.session.service == service
            && match &self.session.destination {
                Destination::Saved { alias, .. } => alias.eq_ignore_ascii_case(account),
                Destination::Temporary(_) => true,
            }
    }
    /// 每次恢复及发起下一步前检查，旧任务不能接管新授权。
    /// # Errors
    /// 账号已撤销、对话被删除、接收方切换或已有其他轮次保存。
    pub fn check(&self) -> Result<(), AiError> {
        self.session.guard.check().map_err(|_| AiError::Cancelled)?;
        match &self.session.destination {
            Destination::Saved { db, id, .. } => {
                db.check_turn(id, &self.session.service, self.revision())
            }
            Destination::Temporary(page) => {
                let log = rig_memory::load(page, "assistant").map_err(|_| AiError::History)?;
                if i64::try_from(log.messages().len() / 2).ok() != Some(self.revision()) {
                    return Err(AiError::History);
                }
                Ok(())
            }
        }
    }
    /// 只在首次构造任务的模型输入时注入一次。
    /// # Errors
    /// 授权失效、工具定义不可编码或最新一轮无法完整放入窗口。
    pub fn context(
        &self,
        prompt: &str,
        preamble: &str,
        tools: &[ToolDefinition],
    ) -> Result<HistoryContext, AiError> {
        self.check()?;
        crate::privacy::check(prompt)?;
        let messages = session::context(&self.window.pairs, prompt, preamble, tools)?;
        Ok(HistoryContext {
            messages,
            tainted: self.tainted() || input::pasted_body(prompt),
        })
    }
    /// 接收仅本次资料前，立即替换首轮草稿标题。取消后复用草稿也不会带出原题。
    /// # Errors
    /// 历史或授权失效。
    pub fn mark_once(&mut self) -> Result<(), AiError> {
        self.once = true;
        self.check()?;
        if self.revision() == 0
            && let Destination::Saved { db, id, .. } = &self.session.destination
        {
            let mut db = db.db()?;
            let draft = db.drafts.get_mut(id).ok_or(AiError::History)?;
            "本次分析".clone_into(&mut draft.title);
        }
        Ok(())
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
        let (prompt, answer, cards) = if self.once {
            ("本次分析", "已结束本次分析，未保留明细。", vec![])
        } else {
            (prompt, answer, cards)
        };
        let revision = self.revision();
        self.session
            .guard
            .with_current(|| match &self.session.destination {
                Destination::Saved { db, id, .. } => db.save(
                    id,
                    &self.session.service,
                    revision,
                    (prompt, answer),
                    model_calls,
                    &LocalMeta {
                        external,
                        cards: cards.into_iter().map(|c| c.0).collect(),
                    },
                ),
                Destination::Temporary(page) => {
                    session::append_page(page, Some(revision), prompt, answer, external)
                }
            })
            .map_err(|_| AiError::Cancelled)?
    }

    fn card(&self, key: HistoryCardKey) -> Result<StoredCard, AiError> {
        let Destination::Saved { db, id, .. } = &self.session.destination else {
            return Err(AiError::History);
        };
        if key.revision != self.revision() {
            return Err(AiError::History);
        }
        self.check()?;
        let turn = i64::try_from(key.turn).map_err(|_| AiError::History)?;
        let meta: Option<String> = db.db()?.conn.query_row(
            "SELECT t.local_meta FROM turns t JOIN conversations c ON c.id=t.conversation
             WHERE c.id=?1 AND c.service=?2 AND c.revision=?3 ORDER BY t.seq LIMIT 1 OFFSET ?4",
            params![id, self.session.service, key.revision, turn],
            |r| r.get(0),
        )?;
        LocalMeta::decode(meta.as_deref())?
            .cards
            .into_iter()
            .nth(key.card)
            .ok_or(AiError::History)
    }
    /// 还原只读条件。调用方按本轮权限重新查询，不恢复此前的许可。
    /// # Errors
    /// 卡片过期、缺少条件或不是查询卡片。
    pub fn refresh(&self, key: HistoryCardKey) -> Result<ReadQuery, AiError> {
        self.card(key)?.query().ok_or(AiError::History)
    }
    /// 仅为宿主已核实完成的单项操作建立关联，整批按实际显示顺序逐项调用。
    /// # Errors
    /// 不是普通会话，或当前事项与成功回读不一致。
    pub fn agenda_card(
        &self,
        store: &AgendaStore,
        item: &AgendaItem,
        scope: AgendaEditScope,
        at: Option<AgendaTime>,
        fetched_at_ms: i64,
    ) -> Result<HistoryCard, AiError> {
        self.check()?;
        let Destination::Saved { alias, .. } = &self.session.destination else {
            return Err(AiError::History);
        };
        let mut current = store
            .get_versioned(alias, item.id)
            .map_err(|_| AiError::History)?
            .ok_or(AiError::History)?;
        // 同步完成会单独清除本机修改位，不改变业务版本。
        current.item.locally_modified = item.locally_modified;
        if &current.item != item {
            return Err(AiError::History);
        }
        HistoryCard::agenda(&current, scope, at, fetched_at_ms)
    }
    /// 返回原操作的系列范围和原发生时间，不授予改撤权限。
    /// # Errors
    /// 没有可核验的本机关联。
    pub fn agenda_scope(
        &self,
        key: HistoryCardKey,
    ) -> Result<(AgendaEditScope, Option<AgendaTime>), AiError> {
        Ok(self.card(key)?.link.ok_or(AiError::History)?.scope())
    }
    /// 根据历史回执读取仍为同一版本的本机事项，不按标题寻找替代项。
    /// # Errors
    /// 账号、关联、事项或版本失效。
    pub fn recheck(&self, key: HistoryCardKey, store: &AgendaStore) -> Result<AgendaItem, AiError> {
        let Destination::Saved { alias, .. } = &self.session.destination else {
            return Err(AiError::History);
        };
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
