use super::{AiError, History};
use chrono::Utc;
use rusqlite::params;
use uuid::Uuid;

#[derive(Clone)]
pub struct PersonalMemories(History);

#[derive(Clone, PartialEq, Eq)]
pub struct PersonalMemory {
    pub id: String,
    pub content: String,
    pub updated_at_ms: i64,
}

fn trimmed(content: &str) -> Result<&str, AiError> {
    let content = content.trim();
    if content.is_empty() {
        return Err(AiError::Configuration);
    }
    Ok(content)
}

impl PersonalMemories {
    /// # Errors
    /// 历史库不可用。
    pub fn open(history: &History) -> Result<Self, AiError> {
        Ok(Self(history.clone()))
    }

    pub(crate) fn history(&self) -> &History {
        &self.0
    }

    /// # Errors
    /// 历史库不可用。
    pub fn account_alias(&self) -> Result<String, AiError> {
        self.history().account_alias()
    }

    /// # Errors
    /// 正文为空或数据库无法写入。
    pub fn add_memory(&self, content: &str) -> Result<String, AiError> {
        self.insert_memory(content, false)?.ok_or(AiError::History)
    }

    pub(crate) fn insert_memory(
        &self,
        content: &str,
        skip_duplicate: bool,
    ) -> Result<Option<String>, AiError> {
        let content = trimmed(content)?;
        let id = Uuid::new_v4().simple().to_string();
        let mut db = self.history().db()?;
        let tx = db.conn.transaction()?;
        let (device, seq) = super::store::next_version(&tx)?;
        let rows = tx.execute(
            "INSERT INTO personal_memories(id,content,updated,device_id,sequence,locally_modified) SELECT ?1,?2,?3,?5,?6,1
             WHERE NOT ?4 OR NOT EXISTS(SELECT 1 FROM personal_memories WHERE deleted_at IS NULL AND content=?2)",
            params![id, content, Utc::now().timestamp_millis(), skip_duplicate,device,seq],
        )?;
        tx.commit()?;
        Ok((rows > 0).then_some(id))
    }

    /// # Errors
    /// 正文为空、记录不存在或数据库无法写入。
    pub fn update_memory(&self, id: &str, content: &str) -> Result<(), AiError> {
        self.change_memory(id, None, Some(content))?
            .then_some(())
            .ok_or(AiError::History)
    }

    /// # Errors
    /// 正文为空、更新目标不存在或数据库无法写入。
    pub fn save_memory(&self, existing: Option<&str>, content: &str) -> Result<String, AiError> {
        let Some(id) = existing else {
            return self.add_memory(content);
        };
        self.update_memory(id, content)?;
        Ok(id.to_owned())
    }

    /// # Errors
    /// 数据库无法读取。
    pub fn list_memories(&self) -> Result<Vec<PersonalMemory>, AiError> {
        let db = self.history().db()?;
        let mut stmt = db.conn.prepare(
            "SELECT id,content,updated FROM personal_memories WHERE deleted_at IS NULL ORDER BY updated DESC,rowid DESC",
        )?;
        let rows = stmt.query_map([], |row| {
            Ok(PersonalMemory {
                id: row.get(0)?,
                content: row.get(1)?,
                updated_at_ms: row.get(2)?,
            })
        })?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    pub(crate) fn change_memory(
        &self,
        id: &str,
        version: Option<i64>,
        content: Option<&str>,
    ) -> Result<bool, AiError> {
        self.write_memory(Some(id), version, content.map(trimmed).transpose()?)
    }

    fn write_memory(
        &self,
        id: Option<&str>,
        version: Option<i64>,
        content: Option<&str>,
    ) -> Result<bool, AiError> {
        let mut db = self.history().db()?;
        let tx = db.conn.transaction()?;
        let (device, seq) = super::store::next_version(&tx)?;
        let rows = tx.execute(
            "UPDATE personal_memories SET content=coalesce(?3,''),
            updated=max(updated+1,?4),device_id=?5,sequence=?6,locally_modified=1,
            deleted_at=CASE WHEN ?3 IS NULL THEN ?4 END
            WHERE deleted_at IS NULL AND (?1 IS NULL OR id=?1) AND (?2 IS NULL OR updated=?2)",
            params![
                id,
                version,
                content,
                Utc::now().timestamp_millis(),
                device,
                seq
            ],
        )?;
        tx.commit()?;
        Ok(rows > 0)
    }

    /// # Errors
    /// 数据库无法写入。
    pub fn delete_memory(&self, id: &str) -> Result<(), AiError> {
        self.change_memory(id, None, None).map(drop)
    }

    /// # Errors
    /// 数据库无法写入。
    pub fn clear_memories(&self) -> Result<(), AiError> {
        self.write_memory(None, None, None).map(drop)
    }

    /// # Errors
    /// 清除本账号对话和记忆时数据库写入失败。
    pub fn clear_local_data(&self) -> Result<(), AiError> {
        let mut db = self.history().db()?;
        let tx = db.conn.transaction()?;
        tx.execute_batch(
            "DELETE FROM history_chunks; DELETE FROM conversations; DELETE FROM personal_memories;",
        )?;
        tx.commit()?;
        db.drafts.clear();
        Ok(())
    }
}
