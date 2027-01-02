//! 读取栅栏、缓存提交。
use super::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    Connection, Crypto, Meta, OfflineRepository, TransactionBehavior, check_watermarks,
    decrypt_and_validate_record, flush_pending_accessed_in_tx, load_body, load_meta,
    require_active, retention, save_meta, write_record,
};
use crate::cache::{CacheWriteMode, CommitOutcome, ReadFence};

mod spoc_selection;

impl OfflineRepository {
    fn current_meta(&self) -> CacheResult<Meta> {
        let meta = load_meta(&self.db)?;
        require_active(&meta)?;
        Ok(meta)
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
        self.modify_record(fence, scope, observation, mode, true, |_| Ok(Some(payload)))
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
        self.modify_record(fence, scope, observation, mode, false, modify)
    }

    /// 导入只写用户库，账号停用由用户库事务检查。
    pub(crate) fn save_schedules(
        &mut self,
        fence: &ReadFence,
        values: &[crate::cache::CachedSemesterSchedule],
    ) -> CacheResult<u64> {
        let meta = load_meta(&self.db)?;
        validate_fence(&meta, fence)?;
        if !crate::cache::schedule::valid_collection(values) {
            return Err(CacheError::InvalidInput);
        }
        self.user.save_imports(values)?;
        Ok(meta.mutation_seq)
    }
    fn modify_record(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        observation: CacheObservation,
        mode: CacheWriteMode,
        select_current_spoc: bool,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> CacheResult<CommitOutcome> {
        scope.validate()?;
        let key = scope.query.key()?;
        let now = observation.attempted_at;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
            .map_err(CacheError::from)?;
        let mut meta = load_meta(&tx)?;
        validate_fence(&meta, fence)?;
        check_watermarks(&tx, &key, &scope.query, fence.started_seq)?;

        let previous = previous_record(&tx, &self.crypto, &key, scope)?;
        let Some(payload) = modify(previous.as_ref())? else {
            return Ok(CommitOutcome {
                publication: crate::cache::CachePublication::Preserved,
                revision: u64::try_from(meta.revision).map_err(|_| CacheError::Corrupt)?,
                mutation_seq: meta.mutation_seq,
            });
        };
        if !payload.matches(&scope.query) {
            return Err(CacheError::InvalidInput);
        }
        let revision = meta.revision.checked_add(1).ok_or(CacheError::Capacity)?;
        let complete = mode == CacheWriteMode::ReplaceComplete;
        let (record, publication) = super::helpers::build_merged_record(
            scope,
            payload,
            observation,
            mode,
            previous,
            revision,
        );
        meta.revision = revision;
        save_meta(&tx, &meta)?;
        flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
        let admission = retention::Admission {
            db: &tx,
            crypto: &self.crypto,

            limits: self.limits,
            now,
        };
        let selection = (select_current_spoc
            || matches!(scope.query, CacheQuery::YgdkOverviewPeriod { .. }))
        .then(|| spoc_selection::Selection::prepare(&admission, fence, &record, complete))
        .transpose()?;
        write_record(&admission, &key, &record)?;
        if let Some(selection) = selection {
            selection.finish(&admission)?;
        }

        tx.commit().map_err(CacheError::from)?;
        Ok(CommitOutcome {
            publication,
            revision: u64::try_from(revision).map_err(|_| CacheError::Corrupt)?,
            mutation_seq: meta.mutation_seq,
        })
    }

    pub(crate) fn revision_with_fence(&self, fence: &ReadFence) -> CacheResult<i64> {
        let meta = self.current_meta()?;
        validate_fence(&meta, fence)?;
        Ok(meta.revision)
    }

    pub(crate) fn read_with_fence(
        &mut self,
        fence: &ReadFence,
        scope: &CacheScope,
        now: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        validate_fence(&self.current_meta()?, fence)?;
        self.read(scope, now)
    }

    /// 读取当前账号库的单调写版本号 `meta.mutation_seq`。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn mutation_seq(&self) -> CacheResult<u64> {
        let meta = self.current_meta()?;
        require_active(&meta)?;
        Ok(meta.mutation_seq)
    }

    /// 无锁获取读取栅栏，用于后续提交前核对是否被并发写入失效。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn begin_fence(&mut self) -> CacheResult<ReadFence> {
        let meta = self.current_meta()?;
        require_active(&meta)?;
        Ok(ReadFence {
            database_id: meta.database_id,
            account_epoch: meta.epoch,
            started_seq: meta.mutation_seq,
        })
    }

    /// 主动退出先调用此持久栅栏，再执行网络注销。
    ///
    /// # Errors
    /// 本地存储失败时不能宣称已可靠退出。
    pub fn deactivate(&mut self) -> CacheResult<()> {
        self.set_active(false)
    }

    /// 显式登录且核实归属后重新开放账号；不恢复任何旧栅栏。
    ///
    /// # Errors
    /// 本地存储失败时返回错误。
    pub fn activate(&mut self) -> CacheResult<()> {
        self.set_active(true)
    }

    /// 清理业务缓存条目并使所有在途写回失效。
    ///
    /// # Errors
    /// 事务失败时保留原数据，不显示清理成功。
    pub fn clear(&mut self) -> CacheResult<()> {
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let mut meta = load_meta(&tx)?;
        advance_epoch(&mut meta)?;
        save_meta(&tx, &meta)?;
        tx.execute("DELETE FROM entries", [])?;
        tx.execute("DELETE FROM scope_watermarks", [])?;
        tx.commit()?;
        self.pending_accessed.clear();
        Ok(())
    }

    fn set_active(&self, active: bool) -> CacheResult<()> {
        let id = load_meta(&self.db)?.database_id;
        self.user.set_active_with_cache(&self.path, active, |tx| {
            let mut meta = load_meta(tx)?;
            if meta.database_id != id {
                return Err(CacheError::Superseded);
            }
            advance_epoch(&mut meta)?;
            meta.active = active;
            save_meta(tx, &meta)
        })
    }
}

fn advance_epoch(meta: &mut Meta) -> CacheResult<()> {
    meta.epoch = meta.epoch.checked_add(1).ok_or(CacheError::Capacity)?;
    advance_mutation(meta)
}

fn validate_fence(meta: &Meta, fence: &ReadFence) -> CacheResult<()> {
    if meta.database_id != fence.database_id || meta.epoch != fence.account_epoch {
        return Err(CacheError::Superseded);
    }
    require_active(meta)
}

fn previous_record(
    db: &Connection,
    crypto: &Crypto,
    key: &str,
    scope: &CacheScope,
) -> CacheResult<Option<CacheRecord>> {
    Ok(load_body(db, key)?
        .and_then(|body| decrypt_and_validate_record(crypto, &body, key, scope).ok()))
}

fn advance_mutation(meta: &mut Meta) -> CacheResult<()> {
    meta.mutation_seq = meta
        .mutation_seq
        .checked_add(1)
        .ok_or(CacheError::Capacity)?;
    Ok(())
}
