//! `SQLite` v9 四表存储与短事务；不持有或等待学校网络客户端。
use super::{
    CACHE_SCHEMA_VERSION, CacheCompleteness, CacheError, CacheKey, CacheLimits, CacheObservation,
    CachePayload, CachePublication, CacheQuery, CacheReadTicket, CacheRecord, CacheResult,
    CacheScope, ReadFence, SubscopeFailure, crypto::Crypto, files,
};
use rusqlite::{Connection, OpenFlags, OptionalExtension, TransactionBehavior, params};
use serde::{Deserialize, Serialize};
use std::{
    collections::HashMap,
    path::{Path, PathBuf},
};

mod helpers;
use helpers::{
    allocate_read, build_merged_record, check_watermarks, flush_pending_accessed_in_tx,
    initialize_database, open_connection, save_control, validate_limits, validate_ticket,
    validate_tickets, write_record,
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
    shared_reads: shared_read::LocalReaders,
    pub(super) pending_accessed: HashMap<Vec<u8>, i64>,
    memory_entries: MemoryEntries,
}

const MAX_PENDING_ACCESSED: usize = 256;

mod memory;
#[cfg(test)]
use memory::MAX_MEMORY_ENTRIES;
use memory::MemoryEntries;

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
    memory_entries: &'a mut MemoryEntries,
}

impl ReadBatch<'_> {
    pub(crate) fn read(
        &mut self,
        scope: &CacheScope,
        now: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        scope.validate()?;
        let key = self.crypto.index(&(self.account, &scope.query))?;
        if crate::repository::BackingMode::for_cache_query(&scope.query)
            == crate::repository::BackingMode::MemoryOnly
        {
            let Some((record, written_seq)) = self.memory_entries.get_for_read(&key, now) else {
                return Ok(None);
            };
            if check_watermarks(
                &self.tx,
                self.crypto,
                self.account,
                &key,
                &scope.query,
                written_seq,
            )
            .is_err()
            {
                self.memory_entries.remove(&key);
                return Ok(None);
            }
            return Ok(Some(record));
        }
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
    let record: CacheRecord = crypto.open(body, key)?;
    if record.scope.query == scope.query && record.payload.matches(&scope.query) {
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
            shared_reads: shared_read::LocalReaders::default(),
            pending_accessed: HashMap::new(),
            memory_entries: MemoryEntries::default(),
        })
    }

    /// 返回文件位置供本地容量管理；禁止将路径写入诊断。
    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// 读取当前账号库的单调写版本号 `control.mutation_seq`。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn mutation_seq(&mut self) -> CacheResult<u64> {
        let tx = self.db.transaction().map_err(CacheError::from)?;
        let control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        Ok(control.mutation_seq)
    }

    /// 无锁获取读取栅栏，用于后续提交前核对是否被跨进程/本进程写失效超越。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn begin_fence(&mut self) -> CacheResult<ReadFence> {
        let tx = self.db.transaction().map_err(CacheError::from)?;
        let control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        Ok(ReadFence {
            database_id: control.database_id,
            account_epoch: control.epoch,
            started_seq: control.mutation_seq,
        })
    }

    fn ensure_local_ticket(
        &self,
        key: &[u8],
        ticket: &CacheReadTicket,
        parent: Option<&CacheReadTicket>,
    ) -> CacheResult<()> {
        if !self.shared_reads.is_latest(key, ticket) {
            return Err(CacheError::Superseded);
        }
        if let Some(parent) = parent {
            let parent_key = self.crypto.index(&(&self.account, &parent.scope.query))?;
            if !self.shared_reads.is_latest(&parent_key, parent) {
                return Err(CacheError::Superseded);
            }
        }
        Ok(())
    }

    /// 在短只读事务中核对在途读取资格，不写 `requests` 表。
    ///
    /// # Errors
    /// 账号关闭、作用域已被写失效或存储故障时返回稳定错误。
    pub fn validate_read(&mut self, ticket: &CacheReadTicket) -> CacheResult<()> {
        let key = self.crypto.index(&(&self.account, &ticket.scope.query))?;
        self.ensure_local_ticket(&key, ticket, None)?;
        let tx = self.db.transaction().map_err(CacheError::from)?;
        validate_ticket(
            &tx,
            &self.crypto,
            &self.account,
            ticket,
            &key,
            self.generation,
        )?;
        tx.commit().map_err(CacheError::from)
    }

    /// 原子续租仍有效的长扫描；推进票据修订并检查水位未超越。
    ///
    /// # Errors
    /// 原票据失效、账号关闭或事务失败时保持原票据不变。
    pub fn renew_read(&mut self, ticket: &mut CacheReadTicket) -> CacheResult<()> {
        let key = self.crypto.index(&(&self.account, &ticket.scope.query))?;
        self.ensure_local_ticket(&key, ticket, None)?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        validate_ticket(
            &tx,
            &self.crypto,
            &self.account,
            ticket,
            &key,
            self.generation,
        )?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        control.revision = control
            .revision
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        save_control(&tx, &self.crypto, &self.account, &control)?;
        tx.commit().map_err(CacheError::from)?;
        ticket.revision = control.revision;
        self.shared_reads.register(key, ticket);
        Ok(())
    }

    /// 分配一次读取凭据（递增 `control.revision` 并记录进程内读者顺序，不写入 `requests` 表）。
    ///
    /// # Errors
    /// 账号已退出、查询非法或本地事务失败时返回错误。
    pub fn begin_read(&mut self, scope: CacheScope) -> CacheResult<CacheReadTicket> {
        self.begin_read_inner(scope, None)
    }

    /// 同事务核对父请求后分配子范围读取凭据。
    ///
    /// # Errors
    /// 父请求失效、范围非法或本地存储错误保持原分类。
    pub fn begin_read_guarded(
        &mut self,
        scope: CacheScope,
        parent: &CacheReadTicket,
    ) -> CacheResult<CacheReadTicket> {
        self.begin_read_inner(scope, Some(parent))
    }

    fn begin_read_inner(
        &mut self,
        scope: CacheScope,
        parent: Option<&CacheReadTicket>,
    ) -> CacheResult<CacheReadTicket> {
        scope.validate()?;
        let key = self.crypto.index(&(&self.account, &scope.query))?;
        if let Some(parent) = parent {
            let parent_key = self.crypto.index(&(&self.account, &parent.scope.query))?;
            if !self.shared_reads.is_latest(&parent_key, parent) {
                return Err(CacheError::Superseded);
            }
        }
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        if let Some(parent) = parent {
            let parent_key = self.crypto.index(&(&self.account, &parent.scope.query))?;
            validate_ticket(
                &tx,
                &self.crypto,
                &self.account,
                parent,
                &parent_key,
                self.generation,
            )?;
        }
        let lineage = shared_read::scope_lineage(&tx, &self.crypto, &key, &scope.query)?;
        let mut ticket = allocate_read(
            &tx,
            &self.crypto,
            &self.account,
            &mut control,
            &key,
            scope,
            lineage,
        )?;
        tx.commit().map_err(CacheError::from)?;
        self.shared_reads.register(key, &mut ticket);
        Ok(ticket)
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
        if crate::repository::BackingMode::for_cache_query(&scope.query)
            == crate::repository::BackingMode::MemoryOnly
        {
            let Some((record, written_seq)) = self.memory_entries.get_for_read(&key, now) else {
                return Ok(None);
            };
            if check_watermarks(
                &tx,
                &self.crypto,
                &self.account,
                &key,
                &scope.query,
                written_seq,
            )
            .is_err()
            {
                drop(tx);
                self.memory_entries.remove(&key);
                return Ok(None);
            }
            return Ok(Some(record));
        }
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
            memory_entries: &mut self.memory_entries,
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

    /// 使用 `ReadFence` 提交缓存写入，强制核对 `scope_watermarks` 并支持局部子作用域合并。
    ///
    /// # Errors
    /// 若 `database_id`/`epoch` 变更或存在 `invalidated_seq > fence.started_seq` 返回 `Superseded`。
    pub fn commit_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        completeness: CacheCompleteness,
        failed_subscopes: Vec<SubscopeFailure>,
    ) -> CacheResult<CachePublication> {
        scope.validate()?;
        if !payload.matches(&scope.query) {
            return Err(CacheError::InvalidInput);
        }
        let now = observation.attempted_at;
        let key = self.crypto.index(&(&self.account, &scope.query))?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        if control.database_id != fence.database_id || control.epoch != fence.account_epoch {
            return Err(CacheError::Superseded);
        }
        check_watermarks(
            &tx,
            &self.crypto,
            &self.account,
            &key,
            &scope.query,
            fence.started_seq,
        )?;

        if crate::repository::BackingMode::for_cache_query(&scope.query)
            == crate::repository::BackingMode::MemoryOnly
        {
            let previous = self.memory_entries.peek_record(&key, now);
            control.revision = control
                .revision
                .checked_add(1)
                .ok_or(CacheError::Capacity)?;
            save_control(&tx, &self.crypto, &self.account, &control)?;
            let (record, outcome) = build_merged_record(
                scope,
                payload,
                observation,
                completeness,
                failed_subscopes,
                previous,
                control.revision,
            )?;
            tx.commit().map_err(CacheError::from)?;
            self.memory_entries
                .insert(key, record, control.mutation_seq, now);
            return Ok(outcome);
        }

        let user_state = scope.query.is_user_state();
        let previous = load_body_for(&tx, &key, user_state)?
            .and_then(|body| self.crypto.open::<CacheRecord>(&body, &key).ok());
        control.revision = control
            .revision
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        save_control(&tx, &self.crypto, &self.account, &control)?;

        let (record, outcome) = build_merged_record(
            scope,
            payload,
            observation,
            completeness,
            failed_subscopes,
            previous,
            control.revision,
        )?;
        write_record(
            &retention::Admission {
                db: &tx,
                crypto: &self.crypto,
                account: &self.account,
                limits: self.limits,
                now,
                pending_accessed: &self.pending_accessed,
            },
            &key,
            &record,
            shared_read::ReadStamp::default(),
        )?;
        self.pending_accessed.remove(&key);
        flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
        tx.commit().map_err(CacheError::from)?;
        Ok(outcome)
    }

    /// 发布已校验的领域内容；较旧代次或写后迟到扫描永远不能落盘。
    ///
    /// # Errors
    /// 载荷不匹配、账号/任务失效、水位超越、容量超限或存储失败时原事务回滚。
    pub fn publish(
        &mut self,
        ticket: &CacheReadTicket,
        payload: CachePayload,
        now: i64,
        completeness: CacheCompleteness,
    ) -> CacheResult<CachePublication> {
        self.publish_inner(
            ticket,
            None,
            payload,
            CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            completeness,
        )
    }

    /// 子条目与扫描父资格在同一事务内验证，防止退出或较新扫描后迟到落盘。
    ///
    /// # Errors
    /// 任一票据失效或发布失败时不修改原内容。
    pub fn publish_guarded(
        &mut self,
        ticket: &CacheReadTicket,
        parent: &CacheReadTicket,
        payload: CachePayload,
        now: i64,
        completeness: CacheCompleteness,
    ) -> CacheResult<CachePublication> {
        self.publish_inner(
            ticket,
            Some(parent),
            payload,
            CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            completeness,
        )
    }

    /// 复用内容保留原取得/校验时间，本次尝试单独计时。
    ///
    /// # Errors
    /// 与普通发布相同；原票据失效时不能发布。
    pub fn publish_observed(
        &mut self,
        ticket: &CacheReadTicket,
        payload: CachePayload,
        observation: CacheObservation,
        completeness: CacheCompleteness,
    ) -> CacheResult<CachePublication> {
        self.publish_inner(ticket, None, payload, observation, completeness)
    }

    fn publish_inner(
        &mut self,
        ticket: &CacheReadTicket,
        parent: Option<&CacheReadTicket>,
        payload: CachePayload,
        observation: CacheObservation,
        completeness: CacheCompleteness,
    ) -> CacheResult<CachePublication> {
        let now = observation.attempted_at;
        let key = self.crypto.index(&(&self.account, &ticket.scope.query))?;
        self.ensure_local_ticket(&key, ticket, parent)?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        validate_tickets(
            &tx,
            &self.crypto,
            &self.account,
            ticket,
            parent,
            &key,
            self.generation,
        )?;
        if !payload.matches(&ticket.scope.query) {
            return Err(CacheError::InvalidInput);
        }
        if crate::repository::BackingMode::for_cache_query(&ticket.scope.query)
            == crate::repository::BackingMode::MemoryOnly
        {
            let control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
            let previous = self.memory_entries.peek_record(&key, now);
            let (mut record, outcome) = build_merged_record(
                &ticket.scope,
                payload,
                observation,
                completeness,
                Vec::new(),
                previous,
                ticket.revision,
            )?;
            record.revision = ticket.revision;
            tx.commit().map_err(CacheError::from)?;
            self.memory_entries
                .insert(key, record, control.mutation_seq, now);
            self.shared_reads.mark_consumed(ticket.revision);
            return Ok(outcome);
        }
        let user_state = ticket.scope.query.is_user_state();
        let previous = load_body_for(&tx, &key, user_state)?
            .and_then(|body| self.crypto.open::<CacheRecord>(&body, &key).ok());
        let (mut record, outcome) = build_merged_record(
            &ticket.scope,
            payload,
            observation,
            completeness,
            Vec::new(),
            previous,
            ticket.revision,
        )?;
        record.revision = ticket.revision;
        write_record(
            &retention::Admission {
                db: &tx,
                crypto: &self.crypto,
                account: &self.account,
                limits: self.limits,
                now,
                pending_accessed: &self.pending_accessed,
            },
            &key,
            &record,
            shared_read::ReadStamp::for_record(ticket, &record),
        )?;
        self.pending_accessed.remove(&key);
        flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        let sealed_control = self.crypto.seal(&control, &control_aad(&self.account))?;
        tx.execute("UPDATE control SET body=?1 WHERE id=1", [sealed_control])
            .map_err(CacheError::from)?;
        tx.commit().map_err(CacheError::from)?;
        self.shared_reads.mark_consumed(ticket.revision);
        Ok(outcome)
    }

    /// 失败只推进尝试时间，不修改原结果取得时间和完整度。
    ///
    /// # Errors
    /// 任务失效、账号已退出或存储故障时返回错误。
    pub fn record_failure(&mut self, ticket: &CacheReadTicket, now: i64) -> CacheResult<()> {
        self.record_failure_inner(ticket, None, now)
    }

    /// 失败元数据同样受扫描父资格保护，不能污染新任务的缓存状态。
    ///
    /// # Errors
    /// 任一票据失效或本地事务失败时不修改原记录。
    pub fn record_failure_guarded(
        &mut self,
        ticket: &CacheReadTicket,
        parent: &CacheReadTicket,
        now: i64,
    ) -> CacheResult<()> {
        self.record_failure_inner(ticket, Some(parent), now)
    }

    fn record_failure_inner(
        &mut self,
        ticket: &CacheReadTicket,
        parent: Option<&CacheReadTicket>,
        now: i64,
    ) -> CacheResult<()> {
        let key = self.crypto.index(&(&self.account, &ticket.scope.query))?;
        self.ensure_local_ticket(&key, ticket, parent)?;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        validate_tickets(
            &tx,
            &self.crypto,
            &self.account,
            ticket,
            parent,
            &key,
            self.generation,
        )?;
        if crate::repository::BackingMode::for_cache_query(&ticket.scope.query)
            == crate::repository::BackingMode::MemoryOnly
        {
            tx.commit().map_err(CacheError::from)?;
            self.memory_entries.mark_failed(&key, now);
            self.shared_reads.mark_consumed(ticket.revision);
            return Ok(());
        }
        let user_state = ticket.scope.query.is_user_state();
        if let Some(body) = load_body_for(&tx, &key, user_state)? {
            let mut record: CacheRecord = self.crypto.open(&body, &key)?;
            record.last_attempt_at = now;
            record.last_attempt_succeeded = false;
            let body = shared_read::seal_record(
                &self.crypto,
                &key,
                &record,
                shared_read::ReadStamp::for_record(ticket, &record),
            )?;
            let table = if user_state { "user_state" } else { "entries" };
            tx.execute(
                &format!("UPDATE {table} SET body=?1 WHERE key=?2"),
                params![body, key],
            )
            .map_err(CacheError::from)?;
        }
        tx.commit().map_err(CacheError::from)?;
        self.shared_reads.mark_consumed(ticket.revision);
        Ok(())
    }

    /// 显式推进一次持久化 `mutation_seq`（用于无本地条目失效域的云盘/云打印写后跨进程通知）。
    ///
    /// # Errors
    /// 账号失活或事务提交失败时返回错误。
    pub fn bump_mutation_seq(&mut self) -> CacheResult<u64> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        let body = self.crypto.seal(&control, &control_aad(&self.account))?;
        tx.execute("UPDATE control SET body=?1 WHERE id=1", [body])
            .map_err(CacheError::from)?;
        tx.commit().map_err(CacheError::from)?;
        Ok(control.mutation_seq)
    }

    /// 主动退出先调用此持久栅栏，再执行网络注销。
    ///
    /// # Errors
    /// 本地存储失败时不能宣称已可靠退出。
    pub fn deactivate(&mut self) -> CacheResult<()> {
        self.advance(Some(false), false)
    }

    /// 显式登录且核实归属后重新开放账号；不恢复任何旧 ticket。
    ///
    /// # Errors
    /// 本地存储失败时返回错误。
    pub fn activate(&mut self) -> CacheResult<()> {
        self.advance(Some(true), false)
    }

    /// 清理业务缓存条目并使所有在途写回失效；永久保留 `user_state`。
    ///
    /// # Errors
    /// 事务失败时保留原数据，不显示清理成功。
    pub fn clear(&mut self) -> CacheResult<()> {
        self.advance(None, true)
    }

    fn advance(&mut self, active: Option<bool>, clear: bool) -> CacheResult<()> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        control.epoch = control.epoch.checked_add(1).ok_or(CacheError::Capacity)?;
        control.mutation_seq = control
            .mutation_seq
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        if let Some(active) = active {
            control.active = active;
        }
        save_control(&tx, &self.crypto, &self.account, &control)?;
        if clear {
            self.pending_accessed.clear();
            self.memory_entries.clear();
            tx.execute("DELETE FROM entries", [])
                .map_err(CacheError::from)?;
            tx.execute("DELETE FROM scope_watermarks", [])
                .map_err(CacheError::from)?;
        }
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
pub use management::{CacheClearReport, CacheUsage};

mod migration;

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

mod shared_read;
pub(crate) use shared_read::SharedReadRecovery;

mod retention;

mod semester;

#[cfg(test)]
mod rebuild_tests;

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

mod rebuild;
pub use rebuild::CacheRecovery;

mod invalidation;
mod recovery;

#[cfg(test)]
pub(super) use invalidation::invalidate_entry_decrypt_calls;
pub use invalidation::{CacheInvalidation, CacheInvalidationReport};
