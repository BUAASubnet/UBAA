//! 账号业务缓存的短事务。
use super::{
    AccountKey, CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheLimits, CacheObservation,
    CachePayload, CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope,
    crypto::Crypto,
};
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};

use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

mod commit;
mod helpers;
use helpers::{
    check_watermarks, flush_pending_accessed_in_tx, initialize_database, open_connection,
    save_meta, validate_limits, write_record,
};

struct Meta {
    epoch: u64,
    revision: i64,
    mutation_seq: u64,
    active: bool,
    database_id: [u8; 16],
}

/// 每个随机账号别名对应一个私有数据库；调用方串行使用实例，多个实例由事务协调。
pub struct OfflineRepository {
    pub(super) db: Connection,
    crypto: Crypto,
    path: PathBuf,
    limits: CacheLimits,
    pub(crate) user: crate::sync::UserDb,
    pub(super) pending_accessed: HashMap<String, i64>,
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
    user: &'a crate::sync::UserDb,
    hits: Vec<(String, i64)>,
    corrupt_keys: Vec<String>,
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
        if scope.query == CacheQuery::ImportedSchedules {
            return self.user.imported_record(scope);
        }
        let key = scope.query.key()?;
        let Some(body) = load_body(&self.tx, &key)? else {
            return Ok(None);
        };
        match decrypt_and_validate_record(self.crypto, &body, &key, scope) {
            Ok(record) => {
                self.hits.push((key, now));
                Ok(Some(record))
            }
            Err(error) => {
                self.corrupt_keys.push(key);
                Err(error)
            }
        }
    }
}

fn decrypt_and_validate_record(
    crypto: &Crypto,
    body: &[u8],
    key: &str,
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
        self.user.account_alias()
    }

    /// 打开独立缓存；错误密钥、未知版本和不安全路径均不降级明文。
    ///
    /// # Errors
    /// 私有路径、数据库、密钥校验或版本不可用时返回稳定缓存错误。
    pub fn open(
        root: &Path,
        account: &str,
        key: &AccountKey,
        limits: CacheLimits,
    ) -> CacheResult<Self> {
        validate_limits(limits)?;
        let paths = crate::internal::sqlite::paths(root, account)?;
        let path = paths.cache_db();
        crate::internal::sqlite::private_file(&paths, &path)?;
        let mut db = open_connection(&path)?;
        let crypto = Crypto::new(account, key);
        initialize_database(&mut db, limits)?;
        let user = crate::sync::UserDb::from_paths(&paths, key)?;
        Ok(Self {
            db,
            crypto,
            path,
            limits,
            user,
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
        self.read_in_tx(|batch| batch.read(scope, now))
    }

    pub(crate) fn read_in_tx<T>(
        &mut self,
        f: impl FnOnce(&mut ReadBatch<'_>) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Deferred)
            .map_err(CacheError::from)?;
        require_active(&load_meta(&tx)?)?;
        let mut batch = ReadBatch {
            tx,
            crypto: &self.crypto,
            user: &self.user,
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
                let _ = write_tx.execute("DELETE FROM entries WHERE query_key=?1", [key]);
                self.pending_accessed.remove(key);
            }
            let _ = write_tx.commit();
        }
        for (key, now) in hits {
            self.record_pending_access(key, now);
        }
        outcome
    }

    fn record_pending_access(&mut self, key: String, now: i64) {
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
        if require_active(&load_meta(&tx)?).is_err() {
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
        if matches!(error, rusqlite::Error::InvalidQuery) {
            return Self::Corrupt;
        }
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

#[cfg(test)]
mod retention_tests;

mod retention;

fn load_meta(db: &Connection) -> CacheResult<Meta> {
    db.query_row(
        "SELECT database_id,epoch,revision,mutation_seq,active FROM meta WHERE id=1",
        [],
        |r| {
            Ok(Meta {
                database_id: r.get(0)?,
                epoch: r.get::<_, i64>(1)?.cast_unsigned(),
                revision: r.get(2)?,
                mutation_seq: r.get::<_, i64>(3)?.cast_unsigned(),
                active: r.get(4)?,
            })
        },
    )
    .map_err(CacheError::from)
}
fn load_body(db: &Connection, key: &str) -> CacheResult<Option<Vec<u8>>> {
    Ok(db
        .query_row(
            "SELECT payload FROM entries WHERE query_key=?1",
            [key],
            |r| r.get(0),
        )
        .optional()?)
}
fn require_active(meta: &Meta) -> CacheResult<()> {
    if meta.active {
        Ok(())
    } else {
        Err(CacheError::Inactive)
    }
}

mod invalidation;

pub use invalidation::{CacheInvalidation, CacheInvalidationReport};

impl ReadBatch<'_> {
    pub(crate) fn booking_scopes(
        &self,
        route: crate::domain::ConnectionMode,
    ) -> CacheResult<Vec<CacheScope>> {
        let mut q = self.tx.prepare(
            "SELECT query_key FROM entries WHERE scope='LibBookBookings' ORDER BY rowid DESC",
        )?;
        let mut rows = q.query([])?;
        let mut scopes = Vec::new();
        while let Some(r) = rows.next()? {
            scopes.push(CacheScope {
                route,
                query: serde_json::from_str(&r.get::<_, String>(0)?)
                    .map_err(|_| CacheError::Corrupt)?,
            });
        }
        Ok(scopes)
    }
}
