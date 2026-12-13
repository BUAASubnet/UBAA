use super::{AiSync, History, SyncError, Uuid};
use rusqlite::{Connection, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::sync::atomic::Ordering;

const SCHEMA: &str = "CREATE TABLE IF NOT EXISTS ai_sync(
    id INTEGER PRIMARY KEY CHECK(id=1),enabled INTEGER NOT NULL,generation INTEGER NOT NULL,
    publisher TEXT NOT NULL,sequence INTEGER NOT NULL,proof BLOB NOT NULL,
    established INTEGER NOT NULL,pending TEXT,pending_id TEXT);
    CREATE TABLE IF NOT EXISTS ai_sync_versions(id TEXT PRIMARY KEY,version BLOB NOT NULL,dirty INTEGER NOT NULL);
    CREATE TRIGGER IF NOT EXISTS ai_chat_changed AFTER UPDATE OF title,updated ON conversations
    BEGIN UPDATE ai_sync_versions SET dirty=1 WHERE id=NEW.id; END;
    CREATE TRIGGER IF NOT EXISTS ai_memory_changed AFTER UPDATE ON personal_memories
    BEGIN UPDATE ai_sync_versions SET dirty=1 WHERE id=NEW.id; END;";

#[derive(Serialize, Deserialize, PartialEq, Eq)]
pub(super) enum Pending {
    Directory(usize),
    Upload { name: String, digest: Vec<u8> },
    Recycle(String),
}

fn configured(db: &Connection) -> rusqlite::Result<bool> {
    db.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_schema WHERE type='table' AND name='ai_sync')",
        [],
        |r| r.get(0),
    )
}
fn generation(db: &Connection) -> Result<i64, SyncError> {
    if !configured(db)? {
        return Ok(0);
    }
    Ok(
        db.query_row("SELECT generation FROM ai_sync WHERE id=1", [], |r| {
            r.get(0)
        })?,
    )
}
fn alias(db: &Connection) -> Result<String, SyncError> {
    Ok(
        db.query_row("SELECT alias FROM history_meta WHERE id=1", [], |r| {
            r.get(0)
        })?,
    )
}
impl super::PersonalMemories {
    /// 本机清除不需要同步密钥。保留密钥校验和未决操作，重启同步后只能先核对上次写入。
    /// # Errors
    /// 数据库不可用时回滚全部清理。
    pub fn clear_local_data(&self) -> Result<(), crate::AiError> {
        let mut db = self.history.db()?;
        let tx = db
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if configured(&tx)? {
            // 在删除正文前撤销旧作业并解除版本关联，以免下次同步从缺失的正文推断出删除记录。
            tx.execute_batch(
                "UPDATE ai_sync SET enabled=0,generation=generation+1 WHERE id=1;
                              DELETE FROM ai_sync_versions;",
            )?;
        }
        tx.execute_batch(
            "UPDATE memory_settings SET enabled=0 WHERE id=1;
                          DELETE FROM conversations;
                          DELETE FROM personal_memories;",
        )?;
        tx.commit()?;
        db.drafts.clear();
        Ok(())
    }
}

impl History {
    /// 当前设备和账号是否明确启用了助手同步，默认关闭。
    /// # Errors
    /// 无法读取本地历史库。
    pub fn sync_enabled(&self) -> Result<bool, SyncError> {
        let db = self.db()?;
        Ok(configured(&db.conn)?
            && db
                .conn
                .query_row("SELECT enabled FROM ai_sync WHERE id=1", [], |r| r.get(0))?)
    }
    /// 本机停用并撤销旧作业。保留对话、记忆和删除记录，不访问云盘。
    /// # Errors
    /// 数据库无法写入。
    pub fn disable_sync(&self) -> Result<(), SyncError> {
        let db = self.db()?;
        if configured(&db.conn)? {
            db.conn.execute(
                "UPDATE ai_sync SET enabled=0,generation=generation+1 WHERE id=1",
                [],
            )?;
        }
        Ok(())
    }
}
// 同一账号的多个历史句柄共用作业占用标记。网络等待时不持有数据库锁。
pub(super) struct Job(History);
impl Drop for Job {
    fn drop(&mut self) {
        if let Ok(mut db) = self.0.db() {
            db.syncing = false;
        }
    }
}

impl AiSync {
    pub(super) fn acquire(&self) -> Result<Job, SyncError> {
        let mut db = self.mem.history.db()?;
        if db.syncing {
            return Err(SyncError::Busy);
        }
        db.syncing = true;
        Ok(Job(self.mem.history.clone()))
    }
    pub(super) fn current_generation(
        history: &History,
        expected_alias: &str,
    ) -> Result<i64, SyncError> {
        let db = history.db()?;
        if !alias(&db.conn)?.eq_ignore_ascii_case(expected_alias) {
            return Err(SyncError::Revoked);
        }
        generation(&db.conn)
    }
    /// 仅在本机用户明确选择同步个人记忆和普通对话时调用。不会连接云盘。
    /// # Errors
    /// 共享账号失效、账号或密钥与已建立的同步不符、数据库写入失败。
    pub fn enable(&self) -> Result<(), SyncError> {
        let _job = self.acquire()?;
        self.guard
            .with_current(|| self.enable_local())
            .map_err(|_| SyncError::Revoked)?
    }

    pub(super) fn check_setup(&self, recover: bool) -> Result<(), SyncError> {
        self.guard.check().map_err(|_| SyncError::Revoked)?;
        self.check_local(&self.mem.history.db()?.conn, recover)
    }
    fn check_local(&self, tx: &Connection, recover: bool) -> Result<(), SyncError> {
        let current = generation(tx)?;
        if current != self.generation.load(Ordering::Acquire) {
            return Err(SyncError::Disabled);
        }
        if current > 0 {
            let (proof, established, pending, enabled): (Vec<u8>, bool, bool, bool) = tx
                .query_row(
                    "SELECT proof,established,pending IS NOT NULL,enabled FROM ai_sync WHERE id=1",
                    [],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?)),
                )?;
            // 停用且没有未决写入时，允许验证另一设备的恢复码。提交换钥还须通过云端认证。
            if pending || (established && (enabled || !recover)) {
                self.cipher
                    .open(alias(tx)?.as_bytes(), &proof)
                    .map_err(|_| SyncError::InvalidKey)?;
            }
        }
        Ok(())
    }
    fn enable_local(&self) -> Result<(), SyncError> {
        let mut db = self.mem.history.db()?;
        let tx = db
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        self.check_local(&tx, self.verified_recovery)?;
        let next = generation(&tx)? + 1;
        let alias = alias(&tx)?;
        tx.execute_batch(SCHEMA)?;
        let proof = self.cipher.seal(alias.as_bytes(), b"")?;
        tx.execute(
            "INSERT INTO ai_sync VALUES(1,1,?1,?2,0,?3,0,NULL,NULL)
             ON CONFLICT(id) DO UPDATE SET enabled=1,generation=excluded.generation,proof=excluded.proof",
            params![next,Uuid::new_v4().simple().to_string(),proof],
        )?;
        tx.commit()?;
        self.generation.store(next, Ordering::Release);
        Ok(())
    }
    pub(super) fn transaction<T>(
        &self,
        f: impl FnOnce(&Connection) -> Result<T, SyncError>,
    ) -> Result<T, SyncError> {
        self.commit(false, f)
    }
    pub(super) fn commit<T>(
        &self,
        clear_drafts: bool,
        f: impl FnOnce(&Connection) -> Result<T, SyncError>,
    ) -> Result<T, SyncError> {
        self.guard
            .with_current(|| {
                let mut db = self.mem.history.db()?;
                let tx = db
                    .conn
                    .transaction_with_behavior(TransactionBehavior::Immediate)?;
                let current = generation(&tx)?;
                if current == 0 || current != self.generation.load(Ordering::Acquire) {
                    return Err(SyncError::Disabled);
                }
                let (enabled, proof): (bool, Vec<u8>) =
                    tx.query_row("SELECT enabled,proof FROM ai_sync WHERE id=1", [], |r| {
                        Ok((r.get(0)?, r.get(1)?))
                    })?;
                if !enabled {
                    return Err(SyncError::Disabled);
                }
                self.cipher
                    .open(alias(&tx)?.as_bytes(), &proof)
                    .map_err(|_| SyncError::InvalidKey)?;
                let value = f(&tx)?;
                tx.commit()?;
                if clear_drafts {
                    db.drafts.clear();
                }
                Ok(value)
            })
            .map_err(|_| SyncError::Revoked)?
    }
    pub(super) fn pending(&self) -> Result<Option<Pending>, SyncError> {
        self.transaction(|db| {
            let value: Option<String> =
                db.query_row("SELECT pending FROM ai_sync WHERE id=1", [], |r| r.get(0))?;
            value
                .map(|s| serde_json::from_str(&s).map_err(|_| SyncError::Local))
                .transpose()
        })
    }
    // 在云盘提交边界内落盘。崩溃、取消和超时后均先查证，不再次提交。
    pub(super) fn mark(&self, op: &Pending) -> Result<(), SyncError> {
        let text = serde_json::to_string(op).map_err(|_| SyncError::Local)?;
        self.transaction(|db| {
            let changed = db.execute(
                "UPDATE ai_sync SET pending=?1,pending_id=lower(hex(randomblob(16))) WHERE id=1 AND pending IS NULL",
                [text],
            )?;
            if changed != 1 {
                return Err(SyncError::OutcomeUnknown);
            }
            Ok(())
        })
    }
    /// 用户核对云盘后只能解除看到的那次未决操作，不产生网络请求。
    /// # Errors
    /// 操作已变化、同步停用或账号失效。
    pub fn dismiss_pending(&self, id: &str) -> Result<(), SyncError> {
        let _job = self.acquire()?;
        self.transaction(|db| {
            let changed = db.execute(
                "UPDATE ai_sync SET pending=NULL,pending_id=NULL WHERE pending_id=?1 AND pending IS NOT NULL",
                [id],
            )?;
            if changed != 1 {
                return Err(SyncError::ConcurrentChange);
            }
            Ok(())
        })
    }
    /// 供本机显示待核对状态，标识不含快照名或正文。
    /// # Errors
    /// 同步停用、账号失效或数据库错误。
    pub fn pending_id(&self) -> Result<Option<String>, SyncError> {
        self.transaction(|db| {
            Ok(
                db.query_row("SELECT pending_id FROM ai_sync WHERE id=1", [], |r| {
                    r.get(0)
                })?,
            )
        })
    }
    pub(super) fn reject(&self, op: &Pending) -> Result<(), SyncError> {
        self.resolve(op, false)
    }
    pub(super) fn finish(&self, op: &Pending) -> Result<(), SyncError> {
        self.resolve(op, true)
    }
    fn resolve(&self, op: &Pending, confirmed: bool) -> Result<(), SyncError> {
        let text = serde_json::to_string(op).map_err(|_| SyncError::Local)?;
        self.transaction(|db| {
            if db.execute(
                "UPDATE ai_sync SET pending=NULL,pending_id=NULL,established=established OR ?2 WHERE id=1 AND pending=?1",
                params![text, confirmed && matches!(op, Pending::Upload { .. })],
            )? != 1
            {
                return Err(SyncError::Revoked);
            }
            Ok(())
        })
    }
}
