//! `SQLite` v9 四表存储与短事务；不持有或等待学校网络客户端。
use super::{
    CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheKey, CacheLimits, CacheObservation,
    CachePayload, CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope,
    crypto::Crypto, files,
};
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

mod commit;
mod helpers;
use helpers::{
    check_watermarks, flush_pending_accessed_in_tx, initialize_database, open_connection,
    save_control, validate_limits, write_record,
};

#[derive(Serialize, Deserialize)]
struct Control {
    schema_version: u32,
    epoch: u64,
    revision: i64,
    mutation_seq: u64,
    active: bool,
    generation: u64,
    database_id: [u8; 16],
}

#[derive(Clone, Copy, Eq, PartialEq)]
struct Generation {
    database_id: [u8; 16],
    counter: u64,
}

impl Control {
    fn handle_generation(&self) -> Generation {
        Generation {
            database_id: self.database_id,
            counter: self.generation,
        }
    }
}

/// 每个随机账号别名对应一个私有数据库；调用方串行使用实例，多个实例由事务协调。
pub struct OfflineRepository {
    pub(super) db: Connection,
    crypto: Crypto,
    account: String,
    path: PathBuf,
    limits: CacheLimits,
    generation: Generation,
    pub(super) pending_accessed: HashMap<Vec<u8>, i64>,
}

const MAX_PENDING_ACCESSED: usize = 256;

impl Drop for OfflineRepository {
    fn drop(&mut self) {
        if !self.pending_accessed.is_empty() {
            let _ = self.flush_pending_accessed();
        }
    }
}

pub(crate) struct ReadBatch<'a> {
    tx: rusqlite::Transaction<'a>,
    crypto: &'a Crypto,
    account: &'a str,
    hits: Vec<(Vec<u8>, i64)>,
    corrupt_keys: Vec<Vec<u8>>,
}

impl ReadBatch<'_> {
    pub(crate) fn read_projected(
        &mut self,
        scope: &CacheScope,
        now: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        let Some(index) = self.read(scope, now)? else {
            return Ok(None);
        };
        let query = match (&scope.query, index.payload) {
            (CacheQuery::SpocSelection, CachePayload::SpocSelection { term }) => {
                CacheQuery::SpocTerm { term }
            }
            (
                CacheQuery::YgdkOverviewSelection { week_start },
                CachePayload::YgdkOverviewSelection {
                    classify_id,
                    term_id,
                },
            ) => CacheQuery::YgdkOverviewPeriod {
                classify_id,
                term_id,
                week_start: week_start.clone(),
            },
            _ => return Err(CacheError::InvalidInput),
        };
        let scope = CacheScope {
            route: scope.route,
            query,
        };
        let Some(mut child) = self.read(&scope, now)? else {
            return Ok(None);
        };
        if let CachePayload::YgdkOverview(value) = &mut child.payload {
            value.trim_to_source_date(child.fetched_at, now)?;
        }
        Ok(Some(child))
    }

    pub(crate) fn read(
        &mut self,
        scope: &CacheScope,
        now: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        scope.validate()?;
        let key = self.crypto.index(&(self.account, &scope.query))?;
        let user_state = scope.query.is_user_state();
        let Some(body) = load_body_for(&self.tx, &key, user_state)? else {
            return Ok(None);
        };
        match decrypt_and_validate_record(self.crypto, &body, &key, scope) {
            Ok(record) => {
                if !user_state {
                    self.hits.push((key, now));
                }
                Ok(Some(record))
            }
            Err(error) => {
                if !user_state {
                    self.corrupt_keys.push(key);
                }
                Err(error)
            }
        }
    }
}

fn decrypt_and_validate_record(
    crypto: &Crypto,
    body: &[u8],
    key: &[u8],
    scope: &CacheScope,
) -> CacheResult<CacheRecord> {
    let mut record: CacheRecord = crypto.open(body, key)?;
    if record.scope.query == scope.query && record.payload.matches(&scope.query) {
        if let CachePayload::Grades(data) = &mut record.payload {
            data.populate_undergraduate_statistics();
        }
        Ok(record)
    } else {
        Err(CacheError::Corrupt)
    }
}

impl OfflineRepository {
    #[must_use]
    pub(crate) fn account_alias(&self) -> &str {
        &self.account
    }

    /// 打开独立缓存；错误密钥、未知版本和不安全路径均不降级明文。
    ///
    /// # Errors
    /// 私有路径、数据库、密钥校验或版本不可用时返回稳定缓存错误。
    pub fn open(
        root: &Path,
        account: &str,
        key: CacheKey,
        limits: CacheLimits,
    ) -> CacheResult<Self> {
        validate_limits(limits)?;
        let path = files::database_path(root, account)?;
        let mut db = open_connection(&path)?;
        let crypto = Crypto::from(key);
        let account = account.to_ascii_lowercase();
        let generation = initialize_database(&mut db, &crypto, &account, limits)?;
        Ok(Self {
            db,
            crypto,
            account,
            path,
            limits,
            generation,
            pending_accessed: HashMap::new(),
        })
    }

    /// 返回文件位置供本地容量管理；禁止将路径写入诊断。
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// 只读本地内容；单条损坏隔离该范围，其余范围保持可读。
    ///
    /// # Errors
    /// 账号已退出、查询非法、单条损坏或存储故障时返回错误。
    pub fn read(&mut self, scope: &CacheScope, now: i64) -> CacheResult<Option<CacheRecord>> {
        scope.validate()?;
        let key = self.crypto.index(&(&self.account, &scope.query))?;
        let user_state = scope.query.is_user_state();
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Deferred)
            .map_err(CacheError::from)?;
        require_active(&load_current_control(
            &tx,
            &self.crypto,
            &self.account,
            self.generation,
        )?)?;
        let Some(body) = load_body_for(&tx, &key, user_state)? else {
            return Ok(None);
        };
        let record = decrypt_and_validate_record(&self.crypto, &body, &key, scope);
        drop(tx);
        match record {
            Ok(record) => {
                if !user_state {
                    self.record_pending_access(key, now);
                }
                Ok(Some(record))
            }
            Err(error) => {
                if !user_state {
                    let write_tx = self
                        .db
                        .transaction_with_behavior(TransactionBehavior::Immediate)
                        .map_err(CacheError::from)?;
                    write_tx
                        .execute("DELETE FROM entries WHERE key=?1", [&key])
                        .map_err(CacheError::from)?;
                    write_tx.commit().map_err(CacheError::from)?;
                    self.pending_accessed.remove(&key);
                }
                Err(error)
            }
        }
    }

    pub(crate) fn read_in_tx<T>(
        &mut self,
        f: impl FnOnce(&mut ReadBatch<'_>) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Deferred)
            .map_err(CacheError::from)?;
        require_active(&load_current_control(
            &tx,
            &self.crypto,
            &self.account,
            self.generation,
        )?)?;
        let mut batch = ReadBatch {
            tx,
            crypto: &self.crypto,
            account: &self.account,
            hits: Vec::new(),
            corrupt_keys: Vec::new(),
        };
        let outcome = f(&mut batch);
        let hits = std::mem::take(&mut batch.hits);
        let corrupt_keys = std::mem::take(&mut batch.corrupt_keys);
        drop(batch);
        if !corrupt_keys.is_empty()
            && let Ok(write_tx) = self
                .db
                .transaction_with_behavior(TransactionBehavior::Immediate)
        {
            for key in &corrupt_keys {
                let _ = write_tx.execute("DELETE FROM entries WHERE key=?1", [key]);
                self.pending_accessed.remove(key);
            }
            let _ = write_tx.commit();
        }
        for (key, now) in hits {
            self.record_pending_access(key, now);
        }
        outcome
    }

    fn record_pending_access(&mut self, key: Vec<u8>, now: i64) {
        self.pending_accessed
            .entry(key)
            .and_modify(|existing| *existing = (*existing).max(now))
            .or_insert(now);
        if self.pending_accessed.len() >= MAX_PENDING_ACCESSED {
            let _ = self.flush_pending_accessed();
        }
    }

    pub(super) fn flush_pending_accessed(&mut self) -> CacheResult<()> {
        if self.pending_accessed.is_empty() {
            return Ok(());
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        if require_active(&load_current_control(
            &tx,
            &self.crypto,
            &self.account,
            self.generation,
        )?)
        .is_err()
        {
            self.pending_accessed.clear();
            return Ok(());
        }
        flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
        tx.commit().map_err(CacheError::from)
    }

    #[cfg(test)]
    pub(crate) fn decrypt_count(&self) -> usize {
        self.crypto.decrypt_count()
    }
}

impl From<rusqlite::Error> for CacheError {
    fn from(error: rusqlite::Error) -> Self {
        match error.sqlite_error_code() {
            Some(rusqlite::ErrorCode::DatabaseBusy | rusqlite::ErrorCode::DatabaseLocked) => {
                Self::Busy
            }
            Some(rusqlite::ErrorCode::DiskFull) => Self::Capacity,
            Some(rusqlite::ErrorCode::DatabaseCorrupt | rusqlite::ErrorCode::NotADatabase) => {
                Self::Corrupt
            }
            _ => Self::Unavailable,
        }
    }
}

#[cfg(test)]
mod management_tests;

mod management;
pub use management::CacheUsage;

fn control_aad(account: &str) -> Vec<u8> {
    [b"ubaa.cache.control.v3\0".as_slice(), account.as_bytes()].concat()
}

fn load_current_control(
    db: &Connection,
    crypto: &Crypto,
    account: &str,
    generation: Generation,
) -> CacheResult<Control> {
    let control = load_control(db, crypto, account)?;
    if control.handle_generation() != generation {
        return Err(CacheError::Superseded);
    }
    Ok(control)
}

#[cfg(test)]
mod retention_tests;

mod retention;

fn load_control(db: &Connection, crypto: &Crypto, account: &str) -> CacheResult<Control> {
    let body: Vec<u8> = db
        .query_row("SELECT body FROM control WHERE id=1", [], |r| r.get(0))
        .map_err(CacheError::from)?;
    crypto.open(&body, &control_aad(account))
}

fn load_body(db: &Connection, key: &[u8]) -> CacheResult<Option<Vec<u8>>> {
    if let Some(body) = load_body_for(db, key, false)? {
        return Ok(Some(body));
    }
    load_body_for(db, key, true)
}

fn load_body_for(db: &Connection, key: &[u8], user_state: bool) -> CacheResult<Option<Vec<u8>>> {
    let sql = if user_state {
        "SELECT body FROM user_state WHERE key=?1"
    } else {
        "SELECT body FROM entries WHERE key=?1"
    };
    db.query_row(sql, [key], |r| r.get(0))
        .optional()
        .map_err(CacheError::from)
}

fn require_active(control: &Control) -> CacheResult<()> {
    if control.active {
        Ok(())
    } else {
        Err(CacheError::Inactive)
    }
}

mod invalidation;

pub use invalidation::{CacheInvalidation, CacheInvalidationReport};

#[cfg(test)]
pub(super) use invalidation::invalidate_entry_decrypt_calls;

impl OfflineRepository {
    /// 旧库按加密索引保存学期，首次接入同步时从用户状态恢复全部已取消的关联。
    pub(crate) fn judge_unlinked(&mut self) -> CacheResult<Vec<(String, String)>> {
        self.begin_fence()?;
        let mut statement = self.db.prepare("SELECT key,body FROM user_state")?;
        let mut rows = statement.query([])?;
        let mut result = Vec::new();
        while let Some(row) = rows.next()? {
            let key: Vec<u8> = row.get(0)?;
            let body: Vec<u8> = row.get(1)?;
            let record: CacheRecord = self.crypto.open(&body, &key)?;
            if let super::CachePayload::JudgeLinkOverrides { term, unlinked } = &record.payload {
                record.scope.validate()?;
                if !record.payload.matches(&record.scope.query)
                    || self.crypto.index(&(&self.account, &record.scope.query))? != key
                {
                    return Err(CacheError::Corrupt);
                }
                result.extend(unlinked.iter().map(|id| (term.clone(), id.clone())));
            }
        }
        Ok(result)
    }
}
