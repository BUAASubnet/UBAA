//! 个人记忆按账号管理，独立于 Rig 会话。本机规划只读取加密标签，不解密记忆正文。
use std::sync::Arc;

use chrono::Utc;
use rusqlite::{Connection, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use uuid::Uuid;
use zeroize::Zeroizing;

use super::{AiError, History, crypto::Cipher};
use crate::memory_tools::SeatPreference;

const KEY_CHECK: &[u8] = b"ubaa.ai.personal-memories.key-check.v1";

/// 复用当前账号的历史数据库。只有显式打开此句柄才会访问长期记忆。
#[derive(Clone)]
pub struct PersonalMemories {
    pub(super) history: History,
    cipher: Arc<Cipher>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemoryKind {
    Preference,
    Goal,
    LearningExperience,
}

/// 每次保存都由调用方提供本次授权依据，不能沿用原记忆的确认结果。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub enum MemorySource {
    ExplicitRequest,
    Inferred {
        confirmed: bool,
    },
    /// 来自该账号的已认证同步快照，不携带其他设备的授权。
    Synced,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
pub enum GoalStatus {
    Active,
    Paused,
    Completed,
}

/// 与主题一起加密，模型按主题召回时仍只返回正文。日期为校园日历日期。
#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize, schemars::JsonSchema)]
#[serde(default, deny_unknown_fields)]
pub struct MemoryStudy {
    /// 学习时段偏好，北京时间距零点的分钟数，左闭右开。只用于本机规划。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub study_window: Option<(u16, u16)>,
    /// 仅用于本机候选排序，不参加正文引用。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub seating: Option<Box<SeatPreference>>,
    pub due_date: Option<String>,
    pub progress: Option<u8>,
    pub status: Option<GoalStatus>,
    pub follow_up: bool,
    pub course: Option<String>,
    pub term: Option<String>,
    pub favorite: bool,
    /// 本人明确提及或逐项确认的课程薄弱点。
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub difficulty: bool,
}

impl MemoryStudy {
    pub(crate) fn valid_for(&self, kind: MemoryKind) -> bool {
        if let Some(seating) = &self.seating {
            return kind == MemoryKind::Preference
                && seating.valid()
                && self
                    == &Self {
                        seating: self.seating.clone(),
                        ..Self::default()
                    };
        }
        match kind {
            MemoryKind::Preference => {
                self.study_window
                    .is_some_and(|(start, end)| start < end && end <= 1440)
                    && self
                        == &Self {
                            study_window: self.study_window,
                            ..Self::default()
                        }
            }
            MemoryKind::Goal => {
                self.study_window.is_none()
                    && self.course.is_none()
                    && self.term.is_none()
                    && !self.favorite
                    && !self.difficulty
                    && self.progress.is_none_or(|value| value <= 100)
                    && self.due_date.as_deref().is_none_or(|raw| {
                        raw.parse::<chrono::NaiveDate>()
                            .is_ok_and(|day| day.to_string() == raw)
                    })
            }
            MemoryKind::LearningExperience => {
                self.study_window.is_none()
                    && (!self.difficulty
                        || self.course.as_ref().is_some_and(|s| !s.trim().is_empty()))
                    && self.due_date.is_none()
                    && self.progress.is_none()
                    && self.status.is_none()
                    && !self.follow_up
            }
        }
    }
}

/// 本地管理所需的完整记录。
#[derive(Clone, PartialEq, Eq)]
pub struct PersonalMemory {
    pub id: String,
    pub kind: MemoryKind,
    pub topic: String,
    pub text: String,
    pub source: MemorySource,
    pub study: Option<MemoryStudy>,
    pub updated_at_ms: i64,
}

enum StudyEdit {
    Keep,
    Replace(Option<MemoryStudy>),
}

#[derive(Serialize, Deserialize)]
struct Labels {
    kind: MemoryKind,
    topic: String,
    source: MemorySource,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    study: Option<MemoryStudy>,
}

fn enabled(conn: &Connection) -> Result<bool, AiError> {
    Ok(conn.query_row(
        "SELECT enabled FROM memory_settings WHERE id=1",
        [],
        |row| row.get(0),
    )?)
}

impl PersonalMemories {
    pub(crate) fn belongs_to(&self, history: &History) -> bool {
        Arc::ptr_eq(&self.history.0, &history.0)
    }

    /// 从账号已有的业务缓存密钥派生记忆专用密钥。首次使用时在同一事务中建表并默认关闭。
    ///
    /// # Errors
    /// 密钥错误、记忆表不完整或数据库不可用时返回 `AiError::History`，不重建已有数据。
    pub fn open(history: &History, account_key: [u8; 32]) -> Result<Self, AiError> {
        let account_key = Zeroizing::new(account_key);
        let mut db = history.db()?;
        let tx = db
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let alias: String =
            tx.query_row("SELECT alias FROM history_meta WHERE id=1", [], |row| {
                row.get(0)
            })?;
        let cipher = Cipher::derive(&account_key, &alias)?;
        let tables: i64 = tx.query_row(
            "SELECT count(*) FROM sqlite_schema WHERE name IN ('memory_settings','personal_memories')",
            [], |row| row.get(0),
        )?;
        match tables {
            0 => {
                tx.execute_batch(
                    "CREATE TABLE memory_settings (
                        id INTEGER PRIMARY KEY CHECK(id=1), enabled INTEGER NOT NULL, proof BLOB NOT NULL
                    );
                    CREATE TABLE personal_memories (
                        id TEXT PRIMARY KEY, updated INTEGER NOT NULL, labels BLOB NOT NULL, body BLOB NOT NULL
                    );",
                )?;
                tx.execute(
                    "INSERT INTO memory_settings VALUES(1,0,?1)",
                    [cipher.seal(KEY_CHECK, b"")?],
                )?;
            }
            2 => {
                // 即使尚无记忆或已清空，也必须用首次打开时留下的认证标签核对密钥。
                let proof: Vec<u8> =
                    tx.query_row("SELECT proof FROM memory_settings WHERE id=1", [], |row| {
                        row.get(0)
                    })?;
                cipher.open(KEY_CHECK, &proof)?;
            }
            _ => return Err(AiError::History),
        }
        tx.commit()?;
        Ok(Self {
            history: history.clone(),
            cipher: Arc::new(cipher),
        })
    }

    /// 当前账号是否允许保存和检索个人记忆，默认关闭。
    ///
    /// # Errors
    /// 无法读取账号设置。
    pub fn memory_enabled(&self) -> Result<bool, AiError> {
        enabled(&self.history.db()?.conn)
    }

    /// 关闭后保留已有记录，仍可通过本地管理接口查看和删除。
    ///
    /// # Errors
    /// 无法保存账号设置。
    pub fn set_memory_enabled(&self, enabled: bool) -> Result<(), AiError> {
        self.history.db()?.conn.execute(
            "UPDATE memory_settings SET enabled=?1 WHERE id=1",
            [enabled],
        )?;
        Ok(())
    }

    /// 仅在用户明确要求或确认本次推断后新增记忆，返回随机 ID。
    ///
    /// # Errors
    /// 功能关闭、缺少确认、主题或正文为空时返回 `AiError::Configuration`，写入失败时返回 `AiError::History`。
    pub fn add_memory(
        &self,
        kind: MemoryKind,
        topic: &str,
        text: &str,
        source: MemorySource,
    ) -> Result<String, AiError> {
        self.save_memory(None, kind, topic, text, source, None)
    }

    /// 修改类别、主题和正文。类别不变时保留学习信息，不重建已删除的记录。
    ///
    /// # Errors
    /// 保存条件同 [`Self::add_memory`]，找不到记录时返回 `AiError::History`。
    pub fn update_memory(
        &self,
        id: &str,
        kind: MemoryKind,
        topic: &str,
        text: &str,
        source: MemorySource,
    ) -> Result<(), AiError> {
        self.write_memory(Some(id), kind, topic, text, source, StudyEdit::Keep)
            .map(|_| ())
    }

    /// 新增或更新一条完整记忆。更新必须指向仍存在的记录，传入 `None` 可移除学习信息。
    ///
    /// # Errors
    /// 保存条件同 [`Self::add_memory`]，学习信息须与记忆类别匹配。
    pub fn save_memory(
        &self,
        existing: Option<&str>,
        kind: MemoryKind,
        topic: &str,
        text: &str,
        source: MemorySource,
        study: Option<MemoryStudy>,
    ) -> Result<String, AiError> {
        self.write_memory(
            existing,
            kind,
            topic,
            text,
            source,
            StudyEdit::Replace(study),
        )
    }

    fn write_memory(
        &self,
        existing: Option<&str>,
        kind: MemoryKind,
        topic: &str,
        text: &str,
        source: MemorySource,
        edit: StudyEdit,
    ) -> Result<String, AiError> {
        let topic = topic.trim();
        let text = text.trim();
        if matches!(
            source,
            MemorySource::Inferred { confirmed: false } | MemorySource::Synced
        ) || topic.is_empty()
            || text.is_empty()
        {
            return Err(AiError::Configuration);
        }
        let mut db = self.history.db()?;
        let tx = db
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if !enabled(&tx)? {
            return Err(AiError::Configuration);
        }
        let id = existing.map_or_else(|| Uuid::new_v4().simple().to_string(), str::to_owned);
        let study = match edit {
            StudyEdit::Replace(study) => study,
            StudyEdit::Keep => {
                let sealed: Vec<u8> = tx.query_row(
                    "SELECT labels FROM personal_memories WHERE id=?1",
                    [&id],
                    |row| row.get(0),
                )?;
                let old = self.open_labels(&id, &sealed)?;
                // 重新编辑正文后，旧偏好的时段或座位条件不再有原文依据。
                if old.kind == kind && kind != MemoryKind::Preference {
                    old.study
                } else {
                    None
                }
            }
        };
        if study.as_ref().is_some_and(|s| {
            !s.valid_for(kind)
                || s.seating.as_ref().is_some_and(|seat| {
                    topic != "选座"
                        || source != MemorySource::ExplicitRequest
                        || !seat.grounded(text)
                })
        }) {
            return Err(AiError::Configuration);
        }
        let (sealed, body) = self.seal_record(&id, kind, topic, text, source, study)?;
        let sql = if existing.is_some() {
            "UPDATE personal_memories SET updated=?2,labels=?3,body=?4 WHERE id=?1"
        } else {
            "INSERT INTO personal_memories(id,updated,labels,body) VALUES(?1,?2,?3,?4)"
        };
        if tx.execute(
            sql,
            params![id, Utc::now().timestamp_millis(), sealed, body],
        )? == 0
        {
            return Err(AiError::History);
        }
        tx.commit()?;
        Ok(id)
    }

    fn open_labels(&self, id: &str, sealed: &[u8]) -> Result<Labels, AiError> {
        let bytes = self.cipher.open(id.as_bytes(), sealed)?;
        serde_json::from_slice(&bytes).map_err(|_| AiError::History)
    }

    pub(super) fn seal_record(
        &self,
        id: &str,
        kind: MemoryKind,
        topic: &str,
        text: &str,
        source: MemorySource,
        study: Option<MemoryStudy>,
    ) -> Result<(Vec<u8>, Vec<u8>), AiError> {
        let labels = Labels {
            kind,
            topic: topic.to_owned(),
            source,
            study,
        };
        let bytes = Zeroizing::new(serde_json::to_vec(&labels).map_err(|_| AiError::History)?);
        let sealed = self.cipher.seal(id.as_bytes(), &bytes)?;
        // 正文认证绑定本次保存的加密标签，不能把其他主题的正文移到当前记录下。
        let body = self.cipher.seal(&sealed, text.as_bytes())?;
        Ok((sealed, body))
    }

    /// 本地管理用的完整列表，按最近更新时间排序。需要上下文时请使用 [`Self::recall_memories`]。
    ///
    /// # Errors
    /// 数据库读取或解密失败。
    pub fn list_memories(&self) -> Result<Vec<PersonalMemory>, AiError> {
        self.read_memories(None, usize::MAX)
    }

    /// 只返回类别、去除首尾空白后的主题均相同的最新正文，最多三条。
    /// 关闭记忆、主题留空或没有匹配时返回空列表。
    ///
    /// # Errors
    /// 数据库读取或解密失败。
    pub fn recall_memories(
        &self,
        kind: MemoryKind,
        topic: &str,
        limit: usize,
    ) -> Result<Vec<String>, AiError> {
        let topic = topic.trim();
        if topic.is_empty() || limit == 0 {
            return Ok(Vec::new());
        }
        Ok(self
            .read_memories(Some((kind, topic)), limit.min(3))?
            .into_iter()
            .map(|m| m.text)
            .collect())
    }

    fn read_memories(
        &self,
        filter: Option<(MemoryKind, &str)>,
        limit: usize,
    ) -> Result<Vec<PersonalMemory>, AiError> {
        self.read_in(&self.history.db()?.conn, filter, limit)
    }

    pub(super) fn read_in(
        &self,
        conn: &Connection,
        filter: Option<(MemoryKind, &str)>,
        limit: usize,
    ) -> Result<Vec<PersonalMemory>, AiError> {
        let mut stmt = conn.prepare(
            "SELECT id,updated,labels,body FROM personal_memories
             WHERE ?1 OR (SELECT enabled FROM memory_settings WHERE id=1)
             ORDER BY updated DESC, rowid DESC",
        )?;
        // 只有管理列表可以在关闭记忆后读取，检索使用同一条 SQL 查询开关和记录。
        let management = filter.is_none();
        let mut rows = stmt.query([management])?;
        let mut result = Vec::new();
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let sealed: Vec<u8> = row.get(2)?;
            let labels = self.open_labels(&id, &sealed)?;
            if filter.is_some_and(|(kind, topic)| kind != labels.kind || topic != labels.topic) {
                continue;
            }
            let body = self.cipher.open(&sealed, &row.get::<_, Vec<u8>>(3)?)?;
            result.push(PersonalMemory {
                id,
                kind: labels.kind,
                topic: labels.topic,
                source: labels.source,
                study: labels.study,
                text: std::str::from_utf8(&body)
                    .map_err(|_| AiError::History)?
                    .to_owned(),
                updated_at_ms: row.get(1)?,
            });
            if result.len() == limit {
                break;
            }
        }
        Ok(result)
    }

    /// 仅返回最新一条选座偏好的正向条件，不解密正文，不从已同步记录继承本机办理许可。
    /// # Errors
    /// 密钥失效或本账号数据库不可读。
    pub fn seat_preference(&self) -> Result<Option<SeatPreference>, AiError> {
        let mut result = None;
        self.visit_study_labels(|kind, topic, source, study| {
            if kind != MemoryKind::Preference || topic != "选座" {
                return false;
            }
            if source == MemorySource::ExplicitRequest {
                result = study.and_then(|s| s.seating).map(|seat| *seat);
            }
            true
        })?;
        Ok(result)
    }

    /// 规划只读取最近的相关标签。回调返回 true 后停止，不读取正文列。
    pub(crate) fn visit_study_labels(
        &self,
        mut accept: impl FnMut(MemoryKind, &str, MemorySource, Option<MemoryStudy>) -> bool,
    ) -> Result<(), AiError> {
        let db = self.history.db()?;
        let mut stmt = db.conn.prepare(
            "SELECT id,labels FROM personal_memories
             WHERE (SELECT enabled FROM memory_settings WHERE id=1)
             ORDER BY updated DESC, rowid DESC",
        )?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let label = self.open_labels(&row.get::<_, String>(0)?, &row.get::<_, Vec<u8>>(1)?)?;
            if accept(label.kind, &label.topic, label.source, label.study) {
                break;
            }
        }
        Ok(())
    }

    /// 删除本账号的一条记忆，重复删除不产生影响。
    ///
    /// # Errors
    /// 数据库无法写入。
    pub fn delete_memory(&self, id: &str) -> Result<(), AiError> {
        self.history
            .db()?
            .conn
            .execute("DELETE FROM personal_memories WHERE id=?1", [id])?;
        Ok(())
    }

    /// 清空本账号的记忆，保留开关和会话历史。
    ///
    /// # Errors
    /// 数据库无法写入。
    pub fn clear_memories(&self) -> Result<(), AiError> {
        self.history
            .db()?
            .conn
            .execute("DELETE FROM personal_memories", [])?;
        Ok(())
    }
}
