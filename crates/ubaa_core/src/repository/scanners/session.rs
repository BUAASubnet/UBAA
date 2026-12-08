//! 按读前栅栏写入扫描范围，并在写入成功后通知读方。
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult,
    CacheScope, CacheWriteMode, CommitOutcome, ReadFence,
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
    scope_key: Option<String>,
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
        let (complete_scope, scope_key) = if let CacheQuery::ScheduleImport { term } = &scope.query
        {
            (
                CacheScope {
                    route: scope.route,
                    query: CacheQuery::ImportedSchedules,
                },
                Some(term.clone()),
            )
        } else {
            (scope.clone(), None)
        };
        let had_complete_cache = fence.storage
            .and_then(|fence| repo.read_cache_with_fence(fence, &complete_scope, now_secs).ok().flatten())
            .is_some_and(|record| {
                record.completeness == CacheCompleteness::Complete
                    && scope_key.as_ref().is_none_or(|term| {
                        matches!(record.payload, CachePayload::ImportedSchedules(values) if values.iter().any(|value| value.term_code == *term))
                    })
            });
        Self {
            repo,
            fence,
            scope,
            resource,
            scope_key,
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

    pub(super) fn observe_revision(&self) -> i64 {
        self.fence
            .storage
            .and_then(|fence| {
                self.repo
                    .with_sqlite(|repo| repo.revision_with_fence(fence))
                    .ok()
            })
            .unwrap_or_default()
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

    pub(super) fn modify_final(
        &self,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> Result<()> {
        self.fence.with_current(|| {
            let fence = self
                .fence
                .storage
                .ok_or_else(|| import_error(crate::cache::CacheError::Unavailable))?;
            let outcome = self
                .repo
                .with_sqlite(|repo| {
                    repo.finish_schedule_import(fence, &self.scope, self.observation, modify)
                })
                .map_err(import_error)?;
            self.emit_after_commit(Ok(outcome), true);
            Ok(())
        })?
    }

    fn emit_after_commit(&self, result: CacheResult<CommitOutcome>, batch_final: bool) -> bool {
        match result {
            Ok(outcome) => {
                self.repo.events().emit(CoreEvent::ResourceUpdated {
                    resource: self.resource.to_owned(),
                    scope_key: self.scope_key.clone(),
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

pub(super) fn import_error(error: crate::cache::CacheError) -> UbaaError {
    if matches!(
        error,
        crate::cache::CacheError::Inactive | crate::cache::CacheError::Superseded
    ) {
        return UbaaError::replaced_session();
    }
    UbaaError::new(
        crate::error::ErrorCode::InternalError,
        crate::error::ErrorKind::Internal,
        error == crate::cache::CacheError::Busy,
        format!("课表保存失败：{error}"),
    )
}
