//! 按账号管理历史，保存问答时记录本机使用的服务。
mod cards;
mod memory;
mod session;
mod store;
mod turn;

use cards::LocalMeta;
pub use cards::{
    HistoryCard, HistoryCardKey, HistoryCardKind, HistoryCardView, HistoryCoverage, HistoryEntry,
    HistoryRow, RecordingPoint,
};

pub use turn::{HistorySession, HistoryTurn};

pub use memory::{PersonalMemories, PersonalMemory};

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
    sync::{Arc, LazyLock, Mutex, MutexGuard, Weak},
};

use chrono::Utc;
use rusqlite::{Connection, TransactionBehavior, params};
use uuid::Uuid;

use crate::AiError;

#[derive(Clone, PartialEq, Eq)]
pub struct ConversationSummary {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    /// 最近一次在本机保存问答的服务配置 ID。同步导入后为空。
    pub service: String,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum VisibleMessage {
    User(String),
    Assistant(String),
}

pub(crate) struct PastConversation {
    pub id: String,
    pub title: String,
    pub updated_at_ms: i64,
    pub turn_count: i64,
    pub turns: Vec<(String, String)>,
}

struct Database {
    alias: String,
    conn: Connection,
    drafts: HashMap<String, String>,
}

// 账号变更必须等待本地数据库操作完成，网络调用不持有这两把锁。
struct DatabaseGuard<'a> {
    db: MutexGuard<'a, Database>,
    _permit: Option<std::fs::File>,
}

impl std::ops::Deref for DatabaseGuard<'_> {
    type Target = Database;
    fn deref(&self) -> &Database {
        &self.db
    }
}

impl std::ops::DerefMut for DatabaseGuard<'_> {
    fn deref_mut(&mut self) -> &mut Database {
        &mut self.db
    }
}

// 同一个库的所有活跃句柄共享首轮草稿，另一句柄的删除和清空也能阻止迟到提交。
type OpenDatabases = HashMap<PathBuf, Weak<Mutex<Database>>>;
static OPEN: LazyLock<Mutex<OpenDatabases>> = LazyLock::new(Mutex::default);

/// 账号专属的本地历史。服务配置 ID 应为稳定的非敏感标识，不能传入 API 密钥。
#[derive(Clone)]
pub struct History(Arc<Mutex<Database>>, ubaa_core::facade::AccountFence);

impl From<rusqlite::Error> for AiError {
    fn from(_: rusqlite::Error) -> Self {
        Self::History
    }
}

impl History {
    /// 打开 `config_dir/ai/<alias>.sqlite`，初始化空库，备份并重建损坏的历史库。
    ///
    /// # Errors
    /// 目录或随机别名无效、数据库不可用、账号或版本不匹配。
    pub fn open(config_dir: &Path, alias: &str) -> Result<Self, AiError> {
        let alias = alias.to_ascii_lowercase();
        let path = store::path(config_dir, &alias)?;
        let mut open = OPEN.lock().map_err(|_| AiError::History)?;
        if let Some(db) = open.get(&path).and_then(Weak::upgrade) {
            return Ok(Self(db, ubaa_core::facade::AccountFence::new(1)));
        }
        open.retain(|_, db| db.strong_count() > 0);
        let db = Arc::new(Mutex::new(Database {
            conn: store::open(&path, &alias)?,
            alias,
            drafts: HashMap::new(),
        }));
        open.insert(path, Arc::downgrade(&db));
        Ok(Self(db, ubaa_core::facade::AccountFence::new(1)))
    }

    #[must_use]
    pub fn with_account_fence(mut self, fence: ubaa_core::facade::AccountFence) -> Self {
        self.1 = fence;
        self
    }

    #[must_use]
    pub fn account_fence(&self) -> &ubaa_core::facade::AccountFence {
        &self.1
    }

    fn db(&self) -> Result<DatabaseGuard<'_>, AiError> {
        let db = self.0.lock().map_err(|_| AiError::History)?;
        let permit = self
            .account_fence()
            .acquire()
            .map_err(|_| AiError::Cancelled)?;
        Ok(DatabaseGuard {
            db,
            _permit: permit,
        })
    }

    /// 预建对话。首轮成功前只在活跃句柄中保留标题，可用同一 ID 重试。
    ///
    /// # Errors
    /// 服务配置 ID 为空或历史不可用。
    pub fn create(&self, service: &str, title: &str) -> Result<String, AiError> {
        validate_service(service)?;
        let id = Uuid::new_v4().simple().to_string();
        self.db()?.drafts.insert(id.clone(), title.to_owned());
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

    pub(crate) fn past_conversations(
        &self,
        exclude_conversation_id: &str,
        since_ms: Option<i64>,
        include_turns: bool,
    ) -> Result<Vec<PastConversation>, AiError> {
        let db = self.db()?;
        let mut stmt = db.conn.prepare(
            "SELECT id,title,updated,revision FROM conversations
             WHERE id<>?1 AND (?2 IS NULL OR updated>=?2) ORDER BY updated DESC,rowid DESC",
        )?;
        let mut rows = stmt.query(params![exclude_conversation_id, since_ms])?;
        let mut conversations = Vec::new();
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let turns = if include_turns {
                store::messages(&db.conn, &id)?
            } else {
                Vec::new()
            };
            conversations.push(PastConversation {
                id,
                title: row.get(1)?,
                updated_at_ms: row.get(2)?,
                turn_count: row.get(3)?,
                turns,
            });
        }
        Ok(conversations)
    }

    pub(crate) fn visible_turns(&self, id: &str) -> Result<Vec<(String, String)>, AiError> {
        store::messages(&self.db()?.conn, id)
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
        store::visible_messages(&db.conn, id)
    }

    /// 在同一快照内读取已保存的正文和版本。
    /// # Errors
    /// 对话不存在或无法读取。
    pub fn preview(&self, id: &str) -> Result<(i64, Vec<VisibleMessage>), AiError> {
        let mut db = self.db()?;
        // 首轮草稿没有已保存的问答。持久化版本从 1 开始。
        if db.drafts.contains_key(id) {
            return Ok((0, Vec::new()));
        }
        let tx = db.conn.transaction()?;
        let revision = tx.query_row(
            "SELECT revision FROM conversations WHERE id=?1",
            [id],
            |r| r.get(0),
        )?;
        let messages = store::visible_messages(&tx, id)?;
        tx.commit()?;
        Ok((revision, messages))
    }

    /// 修改对话标题。
    ///
    /// # Errors
    /// 对话不存在或无法写入。
    pub fn rename(&self, id: &str, title: &str) -> Result<(), AiError> {
        let mut db = self.db()?;
        if let Some(draft) = db.drafts.get_mut(id) {
            title.clone_into(draft);
        } else if db.conn.execute(
            "UPDATE conversations SET title=?2,updated=?3 WHERE id=?1",
            params![id, title, Utc::now().timestamp_millis()],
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

    // 版本和上下文必须来自同一快照；网络请求前已释放锁。
    pub(crate) fn snapshot(&self, id: &str, service: &str) -> Result<session::Window, AiError> {
        validate_service(service)?;
        let mut db = self.db()?;
        let Database { conn, drafts, .. } = &mut *db;
        let tx = conn.transaction()?;
        let revision = conversation_revision(&tx, drafts, id)?;
        let window = if revision == 0 {
            session::Window::default()
        } else {
            session::recent(&tx, id, revision)?
        };
        tx.commit()?;
        Ok(window)
    }

    // 工具交互可能等待用户选择。每次继续前只核对会话版本，不重读会话正文。
    pub(super) fn check_turn(&self, id: &str, revision: i64) -> Result<(), AiError> {
        let db = self.db()?;
        (conversation_revision(&db.conn, &db.drafts, id)? == revision)
            .then_some(())
            .ok_or(AiError::History)
    }

    #[cfg(test)]
    pub(super) fn append(
        &self,
        id: &str,
        service: &str,
        revision: i64,
        prompt: &str,
        answer: &str,
        model_calls: usize,
    ) -> Result<(), AiError> {
        self.save(
            id,
            service,
            revision,
            (prompt, answer),
            model_calls,
            &LocalMeta { cards: Vec::new() },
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
        validate_service(service)?;
        let mut db = self.db()?;
        let model_calls = i64::try_from(model_calls).map_err(|_| AiError::History)?;
        let Database { conn, drafts, .. } = &mut *db;
        let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
        let now = Utc::now().timestamp_millis();
        if revision == 0 {
            let title = drafts.get(id).ok_or(AiError::History)?;
            tx.execute(
                "INSERT INTO conversations(id,title,updated,service,revision) VALUES(?1,?2,?3,?4,1)",
                params![id, title, now, service],
            )?;
        } else if tx.execute(
            "UPDATE conversations SET updated=?4,service=?2,revision=revision+1
            WHERE id=?1 AND revision=?3",
            params![id, service, revision, now],
        )? == 0
        {
            // 另一轮已保存或对话已删除，不能再追加旧上下文生成的回答。
            return Err(AiError::History);
        }
        tx.execute(
            "INSERT INTO turns(conversation,prompt,answer,model_calls,local_meta) VALUES(?1,?2,?3,?4,?5)",
            params![id, prompt, answer, model_calls, local_meta],
        )?;
        tx.commit()?;
        drafts.remove(id);
        Ok(())
    }
}

fn validate_service(service: &str) -> Result<(), AiError> {
    if service.trim().is_empty() {
        return Err(AiError::Configuration);
    }
    Ok(())
}

fn conversation_revision(
    conn: &Connection,
    drafts: &HashMap<String, String>,
    id: &str,
) -> Result<i64, AiError> {
    if drafts.contains_key(id) {
        return Ok(0);
    }
    Ok(conn.query_row(
        "SELECT revision FROM conversations WHERE id=?1",
        [id],
        |row| row.get(0),
    )?)
}
