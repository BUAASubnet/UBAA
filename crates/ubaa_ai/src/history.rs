//! 账号内管理历史，只有最近一次获准的服务可以接收指定对话。
mod cards;
mod crypto;
pub(crate) mod input;
mod memory;
mod session;
mod store;
pub mod sync;
mod turn;

use cards::LocalMeta;
pub use cards::{
    HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView, HistoryCoverage, HistoryEntry,
    HistoryRow,
};
pub(crate) use input::pasted_body;
pub(crate) use session::{append_page, chat_context, page_window};
pub use turn::{HistoryContext, HistorySession, HistoryTurn};

pub use memory::{
    GoalStatus, MemoryKind, MemorySource, MemoryStudy, PersonalMemories, PersonalMemory,
};

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex, MutexGuard, Weak},
};

use chrono::Utc;
#[cfg(test)]
use rig_core::message::Message;
use rusqlite::{Connection, TransactionBehavior, params};
use uuid::Uuid;

use crate::AiError;

#[derive(Clone, PartialEq, Eq)]
pub struct ConversationSummary {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    /// 最近一次获准接收本对话的服务配置 ID。同步导入后为空，须在本机重新授权。
    pub service: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VisibleMessage {
    User(String),
    Assistant(String),
}

struct Draft {
    service: String,
    title: String,
}

struct Database {
    alias: String,
    conn: Connection,
    drafts: HashMap<String, Draft>,
    syncing: bool,
}

// 同一个库的所有活跃句柄共享首轮草稿，另一句柄的删除和清空也能阻止迟到提交。
type OpenDatabases = HashMap<PathBuf, Weak<Mutex<Database>>>;
static OPEN: LazyLock<Mutex<OpenDatabases>> = LazyLock::new(Mutex::default);

/// 账号专属的本地历史。服务配置 ID 应为稳定的非敏感标识，不能传入 API 密钥。
#[derive(Clone)]
pub struct History(Arc<Mutex<Database>>);

impl From<rusqlite::Error> for AiError {
    fn from(_: rusqlite::Error) -> Self {
        Self::History
    }
}

impl History {
    /// 打开 `config_dir/ai/<alias>.sqlite`。只有新文件可以初始化。
    ///
    /// # Errors
    /// 目录或随机别名无效、数据库不可用、账号或版本不匹配。
    pub fn open(config_dir: &Path, alias: &str) -> Result<Self, AiError> {
        let alias = alias.to_ascii_lowercase();
        let path = store::path(config_dir, &alias)?;
        let mut open = OPEN.lock().map_err(|_| AiError::History)?;
        if let Some(db) = open.get(&path).and_then(Weak::upgrade) {
            return Ok(Self(db));
        }
        open.retain(|_, db| db.strong_count() > 0);
        let db = Arc::new(Mutex::new(Database {
            conn: store::open(&path, &alias)?,
            alias,
            drafts: HashMap::new(),
            syncing: false,
        }));
        open.insert(path, Arc::downgrade(&db));
        Ok(Self(db))
    }

    fn db(&self) -> Result<MutexGuard<'_, Database>, AiError> {
        self.0.lock().map_err(|_| AiError::History)
    }

    /// 预建对话。首轮成功前只在活跃句柄中保留标题和服务，可用同一 ID 重试。
    ///
    /// # Errors
    /// 服务配置 ID 为空、包含凭据或历史不可用。
    pub fn create(&self, service: &str, title: &str) -> Result<String, AiError> {
        if service.trim().is_empty() || input::sensitive_input(service) {
            return Err(AiError::Configuration);
        }
        let id = Uuid::new_v4().simple().to_string();
        self.db()?.drafts.insert(
            id.clone(),
            Draft {
                service: service.to_owned(),
                title: input::history_text(title).into_owned(),
            },
        );
        Ok(id)
    }

    /// 按最近更新时间列出本账号所有已保存对话，不依赖服务配置是否仍存在。
    ///
    /// # Errors
    /// 无法读取历史。
    pub fn list(&self) -> Result<Vec<ConversationSummary>, AiError> {
        let db = self.db()?;
        let mut stmt = db.conn.prepare(
            "SELECT id,title,updated,service FROM conversations ORDER BY updated DESC,rowid DESC",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(ConversationSummary {
                id: r.get(0)?,
                title: r.get(1)?,
                updated_at_ms: r.get(2)?,
                service: r.get(3)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// 在当前账号内按字面子串搜索已保存的问答，一个会话只返回一次 ID。
    ///
    /// # Errors
    /// 历史数据库不可用。
    pub fn search_messages(&self, query: &str) -> Result<Vec<String>, AiError> {
        let query = query.trim().to_lowercase();
        if query.is_empty() {
            return Ok(Vec::new());
        }
        let db = self.db()?;
        let mut stmt = db.conn.prepare(
            "SELECT id FROM conversations WHERE EXISTS (
               SELECT 1 FROM turns WHERE conversation = conversations.id
               AND (instr(history_lower(prompt), ?1) OR instr(history_lower(answer), ?1))
             )",
        )?;
        let rows = stmt.query_map([query], |row| row.get(0))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// 读取可见问答。未完成首轮的对话返回空列表。
    ///
    /// # Errors
    /// 对话不存在或无法读取。
    pub fn messages(&self, id: &str) -> Result<Vec<VisibleMessage>, AiError> {
        let db = self.db()?;
        if db.drafts.contains_key(id) {
            return Ok(Vec::new());
        }
        store::messages(&db.conn, id)
    }

    /// 在同一快照内读取接收方确认所依据的正文和版本。
    /// # Errors
    /// 对话不存在或无法读取。
    pub fn preview(&self, id: &str) -> Result<(i64, Vec<VisibleMessage>), AiError> {
        let mut db = self.db()?;
        // 首轮草稿没有已保存的问答。持久化版本从 1 开始，草稿不能用于授权。
        if db.drafts.contains_key(id) {
            return Ok((0, Vec::new()));
        }
        let tx = db.conn.transaction()?;
        let revision = tx.query_row(
            "SELECT revision FROM conversations WHERE id=?1",
            [id],
            |r| r.get(0),
        )?;
        let messages = store::messages(&tx, id)?;
        tx.commit()?;
        Ok((revision, messages))
    }

    /// 修改标题，不把标题发送给模型。
    ///
    /// # Errors
    /// 对话不存在或无法写入。
    pub fn rename(&self, id: &str, title: &str) -> Result<(), AiError> {
        let mut db = self.db()?;
        let title = input::history_text(title);
        if let Some(draft) = db.drafts.get_mut(id) {
            draft.title = title.into_owned();
        } else if db.conn.execute(
            "UPDATE conversations SET title=?2,updated=?3 WHERE id=?1",
            params![id, title, Utc::now().timestamp_millis()],
        )? == 0
        {
            return Err(AiError::History);
        }
        Ok(())
    }

    /// 用户须明确同意将本会话最近最多 10 轮问答和本次提问发给目标服务。
    /// 过长时只摘录这 10 轮中的较早问答，不混入窗口之前的内容。
    /// 切换后原授权失效，切回原服务也须再次确认。
    ///
    /// # Errors
    /// 服务配置 ID 为空或包含凭据、对话尚未保存或已删除、数据库不可写。
    pub fn authorize(&self, id: &str, service: &str, revision: i64) -> Result<(), AiError> {
        if service.trim().is_empty() || input::sensitive_input(service) {
            return Err(AiError::Configuration);
        }
        if self.db()?.conn.execute(
            "UPDATE conversations SET service=?2,revision=revision+1 WHERE id=?1 AND revision=?3",
            params![id, service, revision],
        )? == 0
        {
            return Err(AiError::History);
        }
        Ok(())
    }

    /// 删除指定对话及其所有问答。重复删除不产生影响。
    ///
    /// # Errors
    /// 数据库无法写入。
    pub fn delete(&self, id: &str) -> Result<(), AiError> {
        let mut db = self.db()?;
        db.conn
            .execute("DELETE FROM conversations WHERE id=?1", [id])?;
        db.drafts.remove(id);
        Ok(())
    }

    /// 清空本账号的所有对话，包括尚未完成首轮的草稿。
    ///
    /// # Errors
    /// 数据库无法写入。
    pub fn clear(&self) -> Result<(), AiError> {
        let mut db = self.db()?;
        db.conn.execute("DELETE FROM conversations", [])?;
        db.drafts.clear();
        Ok(())
    }

    /// 读取开库时核实的本机账号别名。
    /// # Errors
    /// 历史库不可用。
    pub fn account_alias(&self) -> Result<String, AiError> {
        Ok(self.db()?.alias.clone())
    }

    pub(crate) fn revision(&self, id: &str, service: &str) -> Result<i64, AiError> {
        let db = self.db()?;
        authorized_revision(&db.conn, &db.drafts, id, service)
    }

    // 版本和上下文必须来自同一快照；网络请求前已释放锁。
    pub(crate) fn snapshot(&self, id: &str, service: &str) -> Result<session::Window, AiError> {
        let mut db = self.db()?;
        let Database { conn, drafts, .. } = &mut *db;
        let tx = conn.transaction()?;
        let revision = authorized_revision(&tx, drafts, id, service)?;
        let window = if revision == 0 {
            session::Window::default()
        } else {
            session::recent(&tx, id, revision)?
        };
        tx.commit()?;
        Ok(window)
    }

    #[cfg(test)]
    pub(crate) fn begin(&self, id: &str, service: &str) -> Result<(i64, Vec<Message>), AiError> {
        let window = self.snapshot(id, service)?;
        Ok((
            window.revision,
            session::context(&window.pairs, "", "", [])?,
        ))
    }

    // 工具交互可能等待用户选择。每次继续前只核对授权版本，不重读会话正文。
    pub(super) fn check_turn(&self, id: &str, service: &str, revision: i64) -> Result<(), AiError> {
        (self.revision(id, service)? == revision)
            .then_some(())
            .ok_or(AiError::History)
    }

    pub(super) fn append(
        &self,
        id: &str,
        service: &str,
        revision: i64,
        prompt: &str,
        answer: &str,
        model_calls: usize,
    ) -> Result<(), AiError> {
        self.append_text(
            id,
            service,
            revision,
            (prompt, answer),
            model_calls,
            input::pasted_body(prompt),
        )
    }

    pub(crate) fn append_text(
        &self,
        id: &str,
        service: &str,
        revision: i64,
        pair: (&str, &str),
        model_calls: usize,
        external: bool,
    ) -> Result<(), AiError> {
        self.save(
            id,
            service,
            revision,
            pair,
            model_calls,
            &LocalMeta {
                external,
                cards: Vec::new(),
            },
        )
    }

    fn save(
        &self,
        id: &str,
        service: &str,
        revision: i64,
        (prompt, answer): (&str, &str),
        model_calls: usize,
        meta: &LocalMeta,
    ) -> Result<(), AiError> {
        let local_meta = serde_json::to_string(meta).map_err(|_| AiError::History)?;
        if service.trim().is_empty() {
            return Err(AiError::History);
        }
        let prompt = input::history_text(prompt);
        let answer = input::history_text(answer);
        let mut db = self.db()?;
        let model_calls = i64::try_from(model_calls).map_err(|_| AiError::History)?;
        let Database { conn, drafts, .. } = &mut *db;
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now = Utc::now().timestamp_millis();
        if revision == 0 {
            let draft = drafts
                .get(id)
                .filter(|d| d.service == service)
                .ok_or(AiError::History)?;
            tx.execute(
                "INSERT INTO conversations(id,title,updated,service,revision) VALUES(?1,?2,?3,?4,1)",
                params![id, draft.title, now, service],
            )?;
        } else if tx.execute(
            "UPDATE conversations SET updated=?4,revision=revision+1
            WHERE id=?1 AND service=?2 AND revision=?3",
            params![id, service, revision, now],
        )? == 0
        {
            // 另一轮已保存、授权已更改或对话已删除，不能再追加旧上下文生成的回答。
            return Err(AiError::History);
        }
        tx.execute(
            "INSERT INTO turns(conversation,prompt,answer,model_calls,local_meta) VALUES(?1,?2,?3,?4,?5)",
            params![id, prompt, answer, model_calls, local_meta],
        )?;
        session::record(&tx, id, tx.last_insert_rowid(), &prompt, &answer)?;
        tx.commit()?;
        drafts.remove(id);
        Ok(())
    }
}

fn authorized_revision(
    conn: &Connection,
    drafts: &HashMap<String, Draft>,
    id: &str,
    service: &str,
) -> Result<i64, AiError> {
    if service.trim().is_empty() {
        return Err(AiError::History);
    }
    if let Some(draft) = drafts.get(id) {
        return (draft.service == service)
            .then_some(0)
            .ok_or(AiError::History);
    }
    Ok(conn.query_row(
        "SELECT revision FROM conversations WHERE id=?1 AND service=?2",
        [id, service],
        |row| row.get(0),
    )?)
}
