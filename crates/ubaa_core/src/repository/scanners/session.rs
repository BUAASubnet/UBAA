//! 按读前栅栏写入扫描范围，并在写入成功后通知读方。
use std::time::{Duration, Instant};

use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult,
    CacheScope, CacheWriteMode, CommitOutcome, ReadFence,
};
use crate::events::CoreEvent;
use crate::repository::Repository;

const PROGRESS_INTERVAL: Duration = Duration::from_millis(800);

pub(super) struct ScanSession<'a> {
    repo: &'a Repository,
    fence: Option<&'a ReadFence>,
    scope: CacheScope,
    resource: &'static str,
    scope_key: Option<String>,
    selection: Option<(CacheScope, CachePayload)>,
    observation: CacheObservation,
    had_complete_cache: bool,
    last_progress: Option<Instant>,
}

impl<'a> ScanSession<'a> {
    pub(super) fn new(
        repo: &'a Repository,
        fence: Option<&'a ReadFence>,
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
        let had_complete_cache = fence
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
            selection: None,
            observation: CacheObservation {
                source_at: now_secs,
                attempted_at: now_secs,
            },
            had_complete_cache,
            last_progress: None,
        }
    }

    pub(super) fn track_spoc_selection(&mut self, term: String) {
        self.selection = Some((
            CacheScope {
                route: self.scope.route,
                query: CacheQuery::SpocSelection,
            },
            CachePayload::SpocSelection { term },
        ));
    }

    pub(super) fn observe_revision(&self) -> i64 {
        self.fence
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
    ) {
        if self.fence.is_none()
            || self.had_complete_cache
            || self
                .last_progress
                .is_some_and(|last| now.saturating_duration_since(last) < PROGRESS_INTERVAL)
        {
            return;
        }
        if let Ok(payload) = payload()
            && self.commit(payload, CacheWriteMode::StagePartial, false)
        {
            self.last_progress = Some(now);
        }
    }

    pub(super) fn commit_final(&self, payload: CachePayload, mode: CacheWriteMode) -> bool {
        self.commit(payload, mode, true)
    }

    fn commit(&self, payload: CachePayload, mode: CacheWriteMode, batch_final: bool) -> bool {
        let Some(fence) = self.fence else {
            return false;
        };
        let result = self
            .repo
            .publish_or_commit(fence, &self.scope, payload, self.observation, mode.clone())
            .and_then(|outcome| {
                if let Some((scope, selection)) = &self.selection {
                    self.repo.publish_or_commit(
                        fence,
                        scope,
                        selection.clone(),
                        self.observation,
                        mode,
                    )
                } else {
                    Ok(outcome)
                }
            });
        self.emit_after_commit(result, batch_final)
    }

    pub(super) fn modify_final(
        &self,
        scope: &CacheScope,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) {
        if let Some(fence) = self.fence {
            self.emit_after_commit(
                self.repo.modify_with_fence(
                    fence,
                    scope,
                    self.observation,
                    CacheWriteMode::ReplaceComplete,
                    modify,
                ),
                true,
            );
        }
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
