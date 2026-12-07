//! 统一缓存与扫描仓储（`Repository`）：
//! 聚合 SQLite v9 持久缓存、纯内存有界临时缓存、`QuerySingleflight`、
//! 写后范围失效与水位推进、`BootstrapSnapshot` 以及自驱扫描器入口。

pub(crate) mod backing;
pub(crate) mod bootstrap;
pub(crate) mod scanners;
pub(crate) mod singleflight;

use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use chrono::{DateTime, FixedOffset};

use crate::cache::{
    CacheCompleteness, CacheError, CacheInvalidation, CacheObservation, CachePayload,
    CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope, OfflineRepository,
    ReadFence, SubscopeFailure,
};
use crate::events::CoreEventBus;

pub(crate) use backing::{BackingMode, MemoryOnlyStore, MemoryResourceKey};
pub use bootstrap::{BootstrapSnapshot, HomeTodoPreviewItem};
pub(crate) use singleflight::{QuerySingleflight, SingleflightKey};

/// `Repository` 为无 `&mut self` 的共享仓储入口，安全支持并发读与写后精确失效。
pub(crate) struct Repository {
    sqlite: Mutex<Arc<Mutex<Option<OfflineRepository>>>>,
    memory: MemoryOnlyStore,
    singleflight: QuerySingleflight,
    events: Arc<CoreEventBus>,
}

impl Repository {
    #[must_use]
    pub(crate) fn new(events: Arc<CoreEventBus>) -> Self {
        Self {
            sqlite: Mutex::new(Arc::new(Mutex::new(None))),
            memory: MemoryOnlyStore::new(),
            singleflight: QuerySingleflight::new(),
            events,
        }
    }

    pub(crate) fn bind_sqlite(&self, repo: OfflineRepository) {
        let slot = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        *slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(repo);
    }

    pub(crate) fn attach_shared_sqlite(&self, shared: Arc<Mutex<Option<OfflineRepository>>>) {
        *self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = shared;
    }

    pub(crate) fn unbind_sqlite(&self) {
        let slot = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        *slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        self.memory.clear();
        self.singleflight.cancel_all();
    }

    #[must_use]
    pub(crate) fn events(&self) -> &CoreEventBus {
        &self.events
    }

    #[must_use]
    pub(crate) fn singleflight(&self) -> &QuerySingleflight {
        &self.singleflight
    }

    pub(crate) fn get_memory_json<T: serde::de::DeserializeOwned>(
        &self,
        key: &MemoryResourceKey,
        now: Instant,
    ) -> Option<T> {
        self.memory.get_json(key, now)
    }

    pub(crate) fn put_memory_json<T: serde::Serialize>(
        &self,
        key: MemoryResourceKey,
        value: &T,
        ttl: Duration,
        now: Instant,
    ) {
        self.memory.put_json(key, value, ttl, now);
    }

    pub(crate) fn with_sqlite<T>(
        &self,
        f: impl FnOnce(&mut OfflineRepository) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let slot = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let mut guard = slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let repo = guard.as_mut().ok_or(CacheError::Unavailable)?;
        f(repo)
    }

    /// 登出前先持久化失活 SQLite 账号栅栏（递增 `epoch` 与 `mutation_seq` 并置 `active = false`）。
    pub(crate) fn deactivate_sqlite(&self) {
        let _ = self.with_sqlite(OfflineRepository::deactivate);
    }

    pub(crate) fn begin_fence(&self) -> CacheResult<Option<ReadFence>> {
        let slot = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let mut guard = slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        match guard.as_mut() {
            Some(repo) => repo.begin_fence().map(Some),
            None => Ok(None),
        }
    }

    pub(crate) fn read_cache(
        &self,
        scope: &CacheScope,
        now_secs: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        self.with_sqlite(|repo| repo.read(scope, now_secs))
    }

    pub(crate) fn publish_or_commit(
        &self,
        fence: Option<&ReadFence>,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        completeness: CacheCompleteness,
        failed_subscopes: Vec<SubscopeFailure>,
    ) -> CacheResult<CachePublication> {
        self.with_sqlite(|repo| {
            let owned_fence;
            let active_fence = if let Some(existing) = fence {
                existing
            } else {
                owned_fence = repo.begin_fence()?;
                &owned_fence
            };
            repo.commit_with_fence(
                active_fence,
                scope,
                payload,
                observation,
                completeness,
                failed_subscopes,
            )
        })
    }

    /// 写后原子失效：`QuerySingleflight` 取消同域在途 + 内存清除 + SQLite 水位推进 `mutation_seq`。
    pub(crate) fn invalidate(
        &self,
        route: crate::domain::ConnectionMode,
        impacts: &[CacheInvalidation],
        extra_queries: &[CacheQuery],
        domains: &[&str],
    ) -> CacheResult<u64> {
        for domain in domains {
            self.singleflight.cancel_domain(domain);
            self.memory.invalidate_domain(domain);
        }
        let mut seq = 0;
        let slot = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let mut guard = slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(repo) = guard.as_mut() {
            for impact in impacts {
                let _ = repo.invalidate(route, impact)?;
            }
            if extra_queries.is_empty() {
                if impacts.is_empty() {
                    seq = repo.bump_mutation_seq()?;
                } else {
                    seq = repo.mutation_seq()?;
                }
            } else {
                seq = repo.invalidate_queries(extra_queries)?;
            }
        }
        Ok(seq)
    }

    pub(crate) fn current_mutation_seq(&self) -> CacheResult<u64> {
        self.with_sqlite(OfflineRepository::mutation_seq)
    }

    pub(crate) fn clear(&self) -> CacheResult<()> {
        self.memory.clear();
        self.singleflight.cancel_all();
        self.with_sqlite(OfflineRepository::clear)
    }

    pub(crate) fn load_bootstrap_snapshot(
        &self,
        agenda_db_path: Option<&Path>,
        now: DateTime<FixedOffset>,
        term_override: Option<&str>,
    ) -> CacheResult<BootstrapSnapshot> {
        self.with_sqlite(|repo| {
            bootstrap::load_bootstrap_snapshot(repo, agenda_db_path, now, term_override)
        })
    }
}
