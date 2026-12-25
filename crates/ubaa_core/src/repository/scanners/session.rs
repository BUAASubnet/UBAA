//! 按读前栅栏写入扫描范围，并在写入成功后通知读方。
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::cache::{
    CacheCompleteness, CacheError, CacheObservation, CachePayload, CacheResult, CacheScope,
    CacheWriteMode, CommitOutcome, ReadFence,
};
use crate::error::{Result, UbaaError};
use crate::events::CoreEvent;
use crate::repository::Repository;
use crate::runtime::{ClientRuntime, RouteSessionState};

const PROGRESS_INTERVAL: Duration = Duration::from_millis(800);

/// 将仓储栅栏绑定到本次实际执行路线的认证代次。
pub(super) struct ScanFence<'a> {
    pub(super) storage: Option<&'a ReadFence>,
    state: Arc<RouteSessionState>,
    authentication: uuid::Uuid,
}

impl<'a> ScanFence<'a> {
    pub(super) fn new(runtime: &ClientRuntime, storage: Option<&'a ReadFence>) -> Self {
        Self {
            storage,
            state: Arc::clone(&runtime.shared),
            authentication: runtime.authentication_generation(),
        }
    }

    pub(super) fn with_current<T>(&self, publish: impl FnOnce() -> T) -> Result<T> {
        let meta = self
            .state
            .meta
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if meta.authentication_generation != self.authentication
            || meta
                .authentication_revoked
                .load(std::sync::atomic::Ordering::Acquire)
        {
            return Err(UbaaError::replaced_session());
        }
        Ok(publish())
    }
}

pub(super) struct ScanSession<'a> {
    repo: &'a Repository,
    fence: &'a ScanFence<'a>,
    scope: CacheScope,
    resource: &'static str,
    select_current_spoc: bool,
    observation: CacheObservation,
    had_complete_cache: bool,
    last_progress: Option<Instant>,
}

impl<'a> ScanSession<'a> {
    pub(super) fn new(
        repo: &'a Repository,
        fence: &'a ScanFence<'a>,
        scope: CacheScope,
        resource: &'static str,
        now_secs: i64,
    ) -> Self {
        let had_complete_cache = fence
            .storage
            .and_then(|fence| {
                repo.read_cache_with_fence(fence, &scope, now_secs)
                    .ok()
                    .flatten()
            })
            .is_some_and(|record| record.completeness == CacheCompleteness::Complete);
        Self {
            repo,
            fence,
            scope,
            resource,
            select_current_spoc: false,
            observation: CacheObservation {
                source_at: now_secs,
                attempted_at: now_secs,
            },
            had_complete_cache,
            last_progress: None,
        }
    }

    pub(super) fn track_spoc_selection(&mut self) {
        self.select_current_spoc = true;
    }

    pub(super) fn stage_partial(
        &mut self,
        now: Instant,
        payload: impl FnOnce() -> CacheResult<CachePayload>,
    ) -> Result<()> {
        if self.fence.storage.is_none()
            || self.had_complete_cache
            || self
                .last_progress
                .is_some_and(|last| now.saturating_duration_since(last) < PROGRESS_INTERVAL)
        {
            return self.fence.with_current(|| ());
        }
        if let Ok(payload) = payload()
            && self.commit(payload, CacheWriteMode::StagePartial, false)?
        {
            self.last_progress = Some(now);
        }
        Ok(())
    }

    pub(super) fn commit_final(&self, payload: CachePayload, mode: CacheWriteMode) -> Result<bool> {
        self.commit(payload, mode, true)
    }

    fn commit(
        &self,
        payload: CachePayload,
        mode: CacheWriteMode,
        batch_final: bool,
    ) -> Result<bool> {
        self.fence.with_current(|| {
            let Some(fence) = self.fence.storage else {
                return false;
            };
            let result = if self.select_current_spoc {
                self.repo
                    .publish_current_spoc(fence, &self.scope, payload, self.observation, mode)
            } else {
                self.repo
                    .publish_or_commit(fence, &self.scope, payload, self.observation, mode)
            };
            self.emit_after_commit(result, batch_final)
        })
    }

    fn emit_after_commit(&self, result: CacheResult<CommitOutcome>, batch_final: bool) -> bool {
        match result {
            Ok(outcome) => {
                self.repo.events().emit(CoreEvent::ResourceUpdated {
                    resource: self.resource.to_owned(),
                    scope_key: None,
                    mutation_seq: outcome.mutation_seq,
                    batch_final,
                });
                true
            }
            Err(error) => {
                tracing::debug!(resource = self.resource, %error, "扫描结果未发布");
                false
            }
        }
    }
}

#[must_use]
pub fn import_error(error: CacheError) -> UbaaError {
    let reason = match error {
        CacheError::Inactive | CacheError::Superseded => return UbaaError::replaced_session(),
        CacheError::Capacity => "cache_capacity_exceeded",
        CacheError::Busy => "cache_busy",
        CacheError::Corrupt => "cache_corrupt",
        CacheError::UnsupportedVersion => "cache_version_unsupported",
        CacheError::InvalidInput => "cache_input_invalid",
        CacheError::Unavailable => "cache_unavailable",
    };
    UbaaError::new(
        crate::error::ErrorCode::InternalError,
        crate::error::ErrorKind::Internal,
        error == CacheError::Busy,
        format!("课表保存失败：{error}"),
    )
    .with_cache_error(error)
    .with_diagnostic("cache", reason)
}
