//! 按账号管理历史，保存问答时记录本机使用的服务。
mod sync;
mod sync_history;
mod sync_memory;
pub use sync::AiSyncError;
pub use sync_history::{fetch_ai_conversation_chunks, sync_ai_history};
pub use sync_memory::sync_ai_memories;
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
use ubaa_core::{
    account::{AccountId, AccountPaths},
    crypto::{AccountCipher, AccountKey, KeyDomain},
};

struct Columns {
    alias: String,
    cipher: AccountCipher,
}
impl Columns {
    fn aad(&self, field: &str, id: &str) -> String {
        format!("{}:{field}:{id}", self.alias)
    }
    fn seal(&self, field: &str, id: &str, value: &str) -> rusqlite::Result<Vec<u8>> {
        self.cipher
            .seal(self.aad(field, id).as_bytes(), value.as_bytes())
            .map_err(|_| rusqlite::Error::InvalidQuery)
    }
    fn read(&self, field: &str, id: &str, bytes: &[u8]) -> rusqlite::Result<String> {
        let plain = self
            .cipher
            .open(self.aad(field, id).as_bytes(), bytes)
            .map_err(|_| rusqlite::Error::InvalidQuery)?;
        String::from_utf8(plain.to_vec()).map_err(|_| rusqlite::Error::InvalidQuery)
    }
    fn register(self: &Arc<Self>, conn: &Connection) -> rusqlite::Result<()> {
        use rusqlite::functions::FunctionFlags;
        let columns = self.clone();
        conn.create_scalar_function("seal", 3, FunctionFlags::SQLITE_DIRECTONLY, move |ctx| {
            columns.seal(
                ctx.get_raw(0).as_str()?,
                ctx.get_raw(1).as_str()?,
                ctx.get_raw(2).as_str()?,
            )
        })?;
        let columns = self.clone();
        conn.create_scalar_function("unseal", 3, FunctionFlags::SQLITE_DIRECTONLY, move |ctx| {
            columns.read(
                ctx.get_raw(0).as_str()?,
                ctx.get_raw(1).as_str()?,
                ctx.get_raw(2).as_blob()?,
            )
        })
    }
}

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
    fence: ubaa_core::facade::AccountFence,
    columns: Arc<Columns>,
    conn: Connection,
    drafts: HashMap<String, String>,
}

// 同一个库的所有活跃句柄共享首轮草稿，另一句柄的删除和清空也能阻止迟到提交。
type OpenDatabases = HashMap<PathBuf, Weak<Mutex<Option<Database>>>>;
static OPEN: LazyLock<Mutex<OpenDatabases>> = LazyLock::new(Mutex::default);

/// 账号专属的本地历史。服务配置 ID 应为稳定的非敏感标识，不能传入 API 密钥。
#[derive(Clone)]
pub struct History(
    Arc<Mutex<Option<Database>>>,
    ubaa_core::facade::AccountFence,
);

impl From<rusqlite::Error> for AiError {
    fn from(_: rusqlite::Error) -> Self {
        Self::History
    }
}

struct DbGuard<'a>(MutexGuard<'a, Option<Database>>);
impl std::ops::Deref for DbGuard<'_> {
    type Target = Database;
    fn deref(&self) -> &Database {
        self.0.as_ref().expect("持锁期间数据库已打开")
    }
}
impl std::ops::DerefMut for DbGuard<'_> {
    fn deref_mut(&mut self) -> &mut Database {
        self.0.as_mut().expect("持锁期间数据库已打开")
    }
}
fn database_path(paths: &AccountPaths) -> Result<PathBuf, AiError> {
    let db = paths.ai_db();
    for parent in db.ancestors().skip(1) {
        match parent.canonicalize() {
            Ok(dir) => return Ok(dir.join(db.strip_prefix(parent).map_err(|_| AiError::History)?)),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(_) => return Err(AiError::History),
        }
    }
    Ok(db)
}

impl History {
    /// # Errors
    /// 目录或账号无效、数据库不可用。
    pub fn open(config_dir: &Path, alias: &str, key: &AccountKey) -> Result<Self, AiError> {
        let id = AccountId::parse(alias).map_err(|_| AiError::Configuration)?;
        Self::from_paths(&AccountPaths::new(config_dir, id), key)
    }
    /// # Errors
    /// 账号目录、密钥或数据库不可用。
    pub fn from_paths(paths: &AccountPaths, key: &AccountKey) -> Result<Self, AiError> {
        let mut open = OPEN.lock().map_err(|_| AiError::History)?;
        paths.ensure_account_dir().map_err(|_| AiError::History)?;
        let alias = paths.account_id().to_string();
        let path = database_path(paths)?;
        let columns = Arc::new(Columns {
            alias,
            cipher: key.derive_cipher(KeyDomain::Ai),
        });
        if let Some(db) = open.get(&path).and_then(Weak::upgrade) {
            let probe = columns.seal("history_meta.alias", "1", &columns.alias)?;
            let guard = db.lock().map_err(|_| AiError::History)?;
            let current = guard.as_ref().ok_or(AiError::Cancelled)?;
            current.columns.read("history_meta.alias", "1", &probe)?;
            return Ok(Self(db.clone(), current.fence.clone()));
        }
        open.retain(|_, v| v.strong_count() > 0);
        let conn = store::open(&path, &columns)?;
        conn.execute_batch("PRAGMA journal_mode=WAL;")?;
        columns.register(&conn)?;
        let fence = ubaa_core::facade::AccountFence::new(1);
        let db = Arc::new(Mutex::new(Some(Database {
            fence: fence.clone(),
            columns,
            conn,
            drafts: HashMap::new(),
        })));
        open.insert(path, Arc::downgrade(&db));
        Ok(Self(db, fence))
    }
    /// 使已有克隆同时失效并释放文件句柄。
    /// # Errors
    /// 历史库锁不可用。
    pub fn close_account(paths: &AccountPaths) -> Result<(), AiError> {
        let mut open = OPEN.lock().map_err(|_| AiError::History)?;
        let path = database_path(paths)?;
        if let Some(db) = open.remove(&path).and_then(|v| v.upgrade())
            && let Some(current) = db.lock().map_err(|_| AiError::History)?.take()
        {
            current.fence.revoke();
        }
        Ok(())
    }

    #[must_use]
    pub fn account_fence(&self) -> &ubaa_core::facade::AccountFence {
        &self.1
    }

    fn db(&self) -> Result<DbGuard<'_>, AiError> {
        let db = self.0.lock().map_err(|_| AiError::History)?;
        self.account_fence()
            .check()
            .map_err(|_| AiError::Cancelled)?;
        if db.is_none() {
            return Err(AiError::Cancelled);
        }
        Ok(DbGuard(db))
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
            "SELECT id,unseal('conversations.title',id,title),updated,coalesce(service,'') FROM conversations WHERE deleted_at IS NULL ORDER BY updated DESC,rowid DESC",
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
            "SELECT id,unseal('conversations.title',id,title),updated,
                (SELECT count(*) FROM turns WHERE conversation=conversations.id AND deleted_at IS NULL)
                + coalesce((SELECT sum(turn_count) FROM history_chunks
                            WHERE conversation_id=conversations.id AND vault_id=(SELECT vault_id FROM history_meta) AND downloaded=0),0)
             FROM conversations
             WHERE deleted_at IS NULL AND id<>?1 AND (?2 IS NULL OR updated>=?2) ORDER BY updated DESC,rowid DESC",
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
            "SELECT t.seq,t.conversation,t.turn_id,t.prompt,t.answer
         FROM turns t JOIN conversations c ON t.conversation=c.id
         WHERE t.seq>?1 AND t.deleted_at IS NULL AND c.deleted_at IS NULL
         ORDER BY t.seq LIMIT 128",
        )?;
        let mut matches = std::collections::BTreeSet::new();
        let mut cursor = 0_i64;
        loop {
            let before = cursor;
            let mut rows = stmt.query([cursor])?;
            while let Some(r) = rows.next()? {
                cursor = r.get(0)?;
                let id: String = r.get(1)?;
                if matches.contains(&id) {
                    continue;
                }
                let turn: String = r.get(2)?;
                for (pos, field) in [(3, "turns.prompt"), (4, "turns.answer")] {
                    if db
                        .columns
                        .read(field, &turn, &r.get::<_, Vec<u8>>(pos)?)?
                        .to_lowercase()
                        .contains(&query)
                    {
                        matches.insert(id);
                        break;
                    }
                }
            }
            if cursor == before {
                break;
            }
        }
        Ok(matches.into_iter().collect())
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
            "SELECT revision FROM conversations WHERE id=?1 AND deleted_at IS NULL",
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
        } else {
            let tx = db.conn.transaction()?;
            let (device, seq) = store::next_version(&tx)?;
            if tx.execute(
                "UPDATE conversations SET title=seal('conversations.title',id,?2),updated=max(updated,?3,title_updated_at+1),
                 title_updated_at=max(title_updated_at+1,?3),title_device_id=?4,title_sequence=?5,
                 locally_modified=1 WHERE id=?1 AND deleted_at IS NULL",
                params![id, title, Utc::now().timestamp_millis(), device, seq],
            )? == 0
            {
                return Err(AiError::History);
            }
            tx.commit()?;
        }
        Ok(())
    }

    /// 删除指定对话及其所有问答。重复删除不产生影响。
    /// # Errors
    /// 数据库无法写入。
    pub fn delete(&self, id: &str) -> Result<(), AiError> {
        self.delete_conversations(Some(id))
    }

    /// 清空本账号的所有对话，包括尚未完成首轮的草稿。
    /// # Errors
    /// 数据库无法写入。
    pub fn clear(&self) -> Result<(), AiError> {
        self.delete_conversations(None)
    }

    fn delete_conversations(&self, id: Option<&str>) -> Result<(), AiError> {
        let mut db = self.db()?;
        let tx = db.conn.transaction()?;
        let (device, seq) = store::next_version(&tx)?;
        tx.execute(
            "UPDATE conversations SET deleted_at=max(updated+1,?2),deletion_device_id=?3,
            deletion_sequence=?4,locally_modified=1,service=NULL,title=seal('conversations.title',id,'')
            WHERE (?1 IS NULL OR id=?1) AND deleted_at IS NULL",
            params![id, Utc::now().timestamp_millis(), device, seq],
        )?;
        tx.execute(
            "DELETE FROM turns WHERE ?1 IS NULL OR conversation=?1",
            [id],
        )?;
        tx.execute(
            "DELETE FROM history_chunks WHERE ?1 IS NULL OR conversation_id=?1",
            [id],
        )?;
        tx.commit()?;
        if let Some(id) = id {
            db.drafts.remove(id);
        } else {
            db.drafts.clear();
        }
        Ok(())
    }

    /// # Errors
    /// 历史库不可读。
    pub fn has_undownloaded_chunks(&self, conversation_id: &str) -> Result<bool, AiError> {
        Ok(self.db()?.conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM history_chunks h JOIN conversations c
          ON h.conversation_id=c.id WHERE c.id=?1 AND c.deleted_at IS NULL AND h.downloaded=0 AND h.vault_id=(SELECT vault_id FROM history_meta))",
            [conversation_id],
            |r| r.get(0),
        )?)
    }

    /// 读取开库时核实的本机账号别名。
    /// # Errors
    /// 历史库不可用。
    pub fn account_alias(&self) -> Result<String, AiError> {
        Ok(self.db()?.columns.alias.clone())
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
        let (device, seq) = store::next_version(&tx)?;
        if revision == 0 {
            let title = drafts.get(id).ok_or(AiError::History)?;
            tx.execute(
                "INSERT INTO conversations(id,title,updated,service,revision,title_updated_at,title_device_id,title_sequence,locally_modified) VALUES(?1,seal('conversations.title',?1,?2),?3,?4,1,?3,?5,?6,1)",
                params![id, title, now, service, device, seq],
            )?;
        } else if tx.execute(
            "UPDATE conversations SET updated=max(updated,?4),service=?2,revision=revision+1,locally_modified=1
            WHERE id=?1 AND revision=?3 AND deleted_at IS NULL",
            params![id, service, revision, now],
        )? == 0
        {
            // 另一轮已保存或对话已删除，不能再追加旧上下文生成的回答。
            return Err(AiError::History);
        }
        tx.execute(
            "INSERT INTO turns(conversation,prompt,answer,model_calls,local_meta,
             turn_id,created_at,sort_order,device_id,sequence)
             VALUES(?1,seal('turns.prompt',?6,?2),seal('turns.answer',?6,?3),?4,seal('turns.local_meta',?6,?5),?6,?7,(SELECT coalesce(max(seq),0)+1 FROM turns),?8,?9)",
            params![
                id,
                prompt,
                answer,
                model_calls,
                local_meta,
                Uuid::new_v4().to_string(),
                now,
                device,
                seq
            ],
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
        "SELECT revision FROM conversations WHERE id=?1 AND deleted_at IS NULL",
        [id],
        |row| row.get(0),
    )?)
}

#[cfg(test)]
impl History {
    pub(crate) fn set_test_meta(&self, id: &str, meta: &str) {
        self.db().unwrap().conn.execute("UPDATE turns SET local_meta=seal('turns.local_meta',turn_id,?1) WHERE conversation=?2",[meta,id]).unwrap();
    }
}
