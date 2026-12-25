//! 读取栅栏、缓存提交。
use super::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    Connection, Control, Crypto, OfflineRepository, TransactionBehavior, check_watermarks,
    decrypt_and_validate_record, flush_pending_accessed_in_tx, load_body_for, load_current_control,
    require_active, retention, save_control, write_record,
};
use crate::cache::{CacheWriteMode, CommitOutcome, ReadFence};

mod spoc_selection;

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
        let key = self.crypto.index(&(&self.account, &scope.query))?;
        let now = observation.attempted_at;
        let tx = self
            .db
            .transaction_with_behavior(TransactionBehavior::Immediate)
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

        let previous = previous_record(&tx, &self.crypto, &key, scope)?;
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
        let selection = select_current_spoc
            .then(|| spoc_selection::Selection::prepare(&admission, fence, &record, complete))
            .transpose()?;
        write_record(&admission, &key, &record)?;
        if let Some(selection) = selection {
            selection.finish(&admission)?;
        }
        self.pending_accessed.remove(&key);
        flush_pending_accessed_in_tx(&tx, &mut self.pending_accessed)?;
        tx.commit().map_err(CacheError::from)?;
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

    /// 读取当前账号库的单调写版本号 `control.mutation_seq`。
    ///
    /// # Errors
    /// 账号已退出、旧句柄或存储故障时返回错误。
    pub fn mutation_seq(&self) -> CacheResult<u64> {
        let control = self.current_control()?;
        require_active(&control)?;
        Ok(control.mutation_seq)
    }

    /// 无锁获取读取栅栏，用于后续提交前核对是否被并发写入失效。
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

    /// 主动退出先调用此持久栅栏，再执行网络注销。
    ///
    /// # Errors
    /// 本地存储失败时不能宣称已可靠退出。
    pub fn deactivate(&mut self) -> CacheResult<()> {
        self.advance(Some(false), false)
    }

    /// 显式登录且核实归属后重新开放账号；不恢复任何旧栅栏。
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

fn advance_mutation(control: &mut Control) -> CacheResult<()> {
    control.mutation_seq = control
        .mutation_seq
        .checked_add(1)
        .ok_or(CacheError::Capacity)?;
    Ok(())
}
