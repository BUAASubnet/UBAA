//! 读取栅栏、缓存提交及供跨进程轮询的水位。
use super::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    Connection, Control, Crypto, Generation, OfflineRepository, TransactionBehavior,
    check_watermarks, decrypt_and_validate_record, flush_pending_accessed_in_tx, load_body_for,
    load_current_control, require_active, retention, save_control, shared_read, write_record,
};
use crate::cache::{CacheWriteMode, CommitOutcome, ReadFence, StorageWatermark};
use crate::repository::BackingMode;
use std::fs::File;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::io::{ErrorKind, Read, Seek, SeekFrom};
use std::path::Path;
use std::time::UNIX_EPOCH;

mod spoc_selection;

#[derive(Clone, Copy)]
enum CommitProjection<'a> {
    None,
    CurrentSpoc,
    ImportedSchedule(&'a CacheScope),
}

impl OfflineRepository {
    fn current_control(&self) -> CacheResult<Control> {
        let control = load_current_control(&self.db, &self.crypto, &self.account, self.generation)?;
        require_active(&control)?;
        Ok(control)
    }

    /// 提交在线读取内容，只推进持久缓存的 `revision`。
    ///
    /// # Errors
    /// 栅栏、水位、载荷或存储不可用时拒绝提交。
    pub fn commit_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        mode: CacheWriteMode,
    ) -> CacheResult<CommitOutcome> {
        self.modify_with_fence(fence, scope, observation, mode, |_| Ok(Some(payload)))
    }

    pub(crate) fn commit_current_spoc_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        mode: CacheWriteMode,
    ) -> CacheResult<CommitOutcome> {
        self.modify_record(
            fence,
            scope,
            observation,
            mode,
            CommitProjection::CurrentSpoc,
            |_| Ok(Some(payload)),
        )
    }

    /// 在同一个写事务中读取当前记录、应用修改并保存。闭包返回 `None` 时保留原记录。
    ///
    /// # Errors
    /// 栅栏失效、修改返回错误或事务失败时保留旧记录。
    pub fn modify_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        observation: CacheObservation,
        mode: CacheWriteMode,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> CacheResult<CommitOutcome> {
        self.modify_record(
            fence,
            scope,
            observation,
            mode,
            CommitProjection::None,
            modify,
        )
    }

    pub(crate) fn finish_schedule_import(
        &mut self,
        fence: &ReadFence,
        stage: &CacheScope,
        observation: CacheObservation,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> CacheResult<CommitOutcome> {
        self.modify_record(
            fence,
            &CacheScope {
                route: stage.route,
                query: CacheQuery::ImportedSchedules,
            },
            observation,
            CacheWriteMode::ReplaceComplete,
            CommitProjection::ImportedSchedule(stage),
            modify,
        )
    }

    fn modify_record(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        observation: CacheObservation,
        mode: CacheWriteMode,
        projection: CommitProjection<'_>,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> CacheResult<CommitOutcome> {
        scope.validate()?;
        let key = self.crypto.index(&(&self.account, &scope.query))?;
        let stage_key = match projection {
            CommitProjection::ImportedSchedule(stage) => {
                Some(self.crypto.index(&(&self.account, &stage.query))?)
            }
            CommitProjection::None | CommitProjection::CurrentSpoc => None,
        };
        let now = observation.attempted_at;
        let memory_only = BackingMode::for_cache_query(&scope.query) == BackingMode::MemoryOnly;
        let behavior = if memory_only {
            TransactionBehavior::Deferred
        } else {
            TransactionBehavior::Immediate
        };
        let tx = self
            .db
            .transaction_with_behavior(behavior)
            .map_err(CacheError::from)?;
        let mut control = load_current_control(&tx, &self.crypto, &self.account, self.generation)?;
        validate_fence(&control, fence)?;
        check_watermarks(
            &tx,
            &self.crypto,
            &self.account,
            &key,
            &scope.query,
            fence.started_seq,
        )?;

        let previous = if memory_only {
            self.memory_entries.peek_record(&key, now)
        } else {
            previous_record(&tx, &self.crypto, &key, scope)?
        };
        let Some(payload) = modify(previous.as_ref())? else {
            return Ok(CommitOutcome {
                publication: crate::cache::CachePublication::Preserved,
                revision: u64::try_from(control.revision).map_err(|_| CacheError::Corrupt)?,
                mutation_seq: control.mutation_seq,
            });
        };
        if !payload.matches(&scope.query) {
            return Err(CacheError::InvalidInput);
        }
        let revision = control
            .revision
            .checked_add(1)
            .ok_or(CacheError::Capacity)?;
        let complete = mode == CacheWriteMode::ReplaceComplete;
        let (record, publication) = super::helpers::build_merged_record(
            scope,
            payload,
            observation,
            mode,
            previous,
            revision,
        );
        if memory_only {
            drop(tx);
            self.memory_entries
                .insert(key, record, control.mutation_seq, now);
        } else {
            control.revision = revision;
            if scope.query.is_user_preference() {
                advance_mutation(&mut control)?;
            }
            save_control(&tx, &self.crypto, &self.account, &control)?;
            let admission = retention::Admission {
                db: &tx,
                crypto: &self.crypto,
                account: &self.account,
                limits: self.limits,
                now,
                pending_accessed: &self.pending_accessed,
            };
            let selection = matches!(projection, CommitProjection::CurrentSpoc)
                .then(|| spoc_selection::Selection::prepare(&admission, fence, &record, complete))
                .transpose()?;
            write_record(&admission, &key, &record, shared_read::ReadStamp::default())?;
            if let Some(selection) = selection {
                selection.finish(&admission)?;
            }
            if let Some(key) = &stage_key {
                // 历史版本曾把临时导入行保存到 entries，按该学期的精确键清理。
                tx.execute("DELETE FROM entries WHERE key=?1", [key])
                    .map_err(CacheError::from)?;
            }
            self.pending_accessed.remove(&key);
            flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
            tx.commit().map_err(CacheError::from)?;
            if let Some(key) = &stage_key {
                self.memory_entries.remove(key);
                self.pending_accessed.remove(key);
            }
        }
        Ok(CommitOutcome {
            publication,
            revision: u64::try_from(revision).map_err(|_| CacheError::Corrupt)?,
            mutation_seq: control.mutation_seq,
        })
    }

    pub(crate) fn revision_with_fence(&self, fence: &ReadFence) -> CacheResult<i64> {
        let control = self.current_control()?;
        validate_fence(&control, fence)?;
        Ok(control.revision)
    }

    pub(crate) fn read_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        now: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        validate_fence(&self.current_control()?, fence)?;
        self.read(scope, now)
    }

    /// 读取缓存业务写入序号，并采样当前账号的日程文件状态。
    ///
    /// # Errors
    /// 账号不可用或日程文件读取失败时返回缓存错误。
    pub fn storage_watermark(&self) -> CacheResult<StorageWatermark> {
        let cache_mutation_seq = self.mutation_seq()?;
        let root = self
            .path
            .parent()
            .and_then(Path::parent)
            .ok_or(CacheError::Unavailable)?;
        let agenda = root.join("agenda");
        let db = agenda.join(format!("{}.sqlite", self.account));
        let wal = agenda.join(format!("{}.sqlite-wal", self.account));
        let shm = agenda.join(format!("{}.sqlite-shm", self.account));
        let agenda_change_fingerprint = agenda_fingerprint(&db, &wal, &shm)?;
        Ok(StorageWatermark {
            cache_mutation_seq,
            agenda_change_fingerprint,
        })
    }
    /// 读取当前账号库的单调写版本号 `control.mutation_seq`。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn mutation_seq(&self) -> CacheResult<u64> {
        let control = self.current_control()?;
        require_active(&control)?;
        Ok(control.mutation_seq)
    }

    /// 无锁获取读取栅栏，用于后续提交前核对是否被跨进程/本进程写失效超越。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn begin_fence(&mut self) -> CacheResult<ReadFence> {
        let control = self.current_control()?;
        require_active(&control)?;
        Ok(ReadFence {
            database_id: control.database_id,
            account_epoch: control.epoch,
            started_seq: control.mutation_seq,
        })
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
        let seq = bump_mutation_control(&tx, &self.crypto, &self.account, self.generation)?;
        tx.commit().map_err(CacheError::from)?;
        Ok(seq)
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
        advance_mutation(&mut control)?;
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
}

fn validate_fence(control: &Control, fence: &ReadFence) -> CacheResult<()> {
    if control.database_id != fence.database_id || control.epoch != fence.account_epoch {
        return Err(CacheError::Superseded);
    }
    require_active(control)
}

fn previous_record(
    db: &Connection,
    crypto: &Crypto,
    key: &[u8],
    scope: &CacheScope,
) -> CacheResult<Option<CacheRecord>> {
    let user_state = scope.query.is_user_state();
    let stored = load_body_for(db, key, user_state)?
        .map(|body| decrypt_and_validate_record(crypto, &body, key, scope))
        .transpose();
    if user_state && !matches!(scope.query, CacheQuery::JudgeLinkOverrides { .. }) {
        stored
    } else {
        Ok(stored.unwrap_or_default())
    }
}

pub(super) fn bump_mutation_control(
    db: &Connection,
    crypto: &Crypto,
    account: &str,
    generation: Generation,
) -> CacheResult<u64> {
    let mut control = load_current_control(db, crypto, account, generation)?;
    require_active(&control)?;
    advance_mutation(&mut control)?;
    save_control(db, crypto, account, &control)?;
    Ok(control.mutation_seq)
}

fn advance_mutation(control: &mut Control) -> CacheResult<()> {
    control.mutation_seq = control
        .mutation_seq
        .checked_add(1)
        .ok_or(CacheError::Capacity)?;
    Ok(())
}

fn agenda_fingerprint(db: &Path, wal: &Path, shm: &Path) -> CacheResult<u64> {
    let mut counter = [0; 4];
    match File::open(db) {
        Ok(mut file) => {
            file.seek(SeekFrom::Start(24))
                .map_err(|_| CacheError::Unavailable)?;
            if let Err(error) = file.read_exact(&mut counter) {
                if error.kind() != ErrorKind::UnexpectedEof {
                    return Err(CacheError::Unavailable);
                }
                counter = [0; 4];
            }
        }
        Err(error) if error.kind() == ErrorKind::NotFound => {}
        Err(_) => return Err(CacheError::Unavailable),
    }
    let counter = u64::from(u32::from_be_bytes(counter));
    match File::open(wal) {
        Ok(mut file) => {
            let meta = file.metadata().map_err(|_| CacheError::Unavailable)?;
            let mtime = meta.modified().map_err(|_| CacheError::Unavailable)?;
            let mtime_ns = mtime.duration_since(UNIX_EPOCH).map_or(0, |d| d.as_nanos());
            let mut hasher = DefaultHasher::new();
            // WAL 头记录重启序号和 salts，索引头记录每次提交及最后一帧校验值。
            let wal_header = read_header::<32>(&mut file)?;
            let index_header = match File::open(shm) {
                Ok(mut file) => read_header::<48>(&mut file)?,
                Err(error) if error.kind() == ErrorKind::NotFound => None,
                Err(_) => return Err(CacheError::Unavailable),
            };
            (counter, meta.len(), mtime_ns, wal_header, index_header).hash(&mut hasher);
            Ok(hasher.finish())
        }
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(counter),
        Err(_) => Err(CacheError::Unavailable),
    }
}

fn read_header<const N: usize>(file: &mut File) -> CacheResult<Option<[u8; N]>> {
    let mut header = [0; N];
    match file.read_exact(&mut header) {
        Ok(()) => Ok(Some(header)),
        Err(error) if error.kind() == ErrorKind::UnexpectedEof => Ok(None),
        Err(_) => Err(CacheError::Unavailable),
    }
}
