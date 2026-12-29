//! 统一缓存与扫描仓储（`Repository`）：
//! 聚合 SQLite v9 持久缓存、纯内存有界临时缓存、`QuerySingleflight`、
//! 写后范围失效与水位推进、`BootstrapSnapshot` 以及自驱扫描器入口。

pub(crate) mod backing;
pub(crate) mod bootstrap;
pub(crate) mod scanners;
pub(crate) mod singleflight;

use std::path::Path;
use std::sync::{Arc, Mutex, RwLock};
use std::time::Duration;

use chrono::{DateTime, FixedOffset};

use crate::cache::{
    CacheError, CacheInvalidation, CacheObservation, CachePayload, CacheQuery, CacheRecord,
    CacheResult, CacheScope, CacheWriteMode, CommitOutcome, OfflineRepository, ReadFence,
};
use crate::events::CoreEventBus;
use crate::facade::AccountFence;
use crate::time::RealTimestamp;

pub(crate) use backing::{MemoryOnlyStore, MemoryReadGeneration, MemoryResourceKey};
pub use bootstrap::{BootstrapSnapshot, CachedTodaySchedule, CachedWeekSchedule};
pub(crate) use singleflight::{QuerySingleflight, SingleflightKey};

/// `Repository` 为无 `&mut self` 的共享仓储入口，安全支持并发读与写后精确失效。
pub(crate) struct Repository {
    sqlite: Mutex<Option<SqliteBinding>>,
    pub(crate) account_fence: Arc<RwLock<Option<AccountFence>>>,
    memory: MemoryOnlyStore,
    singleflight: QuerySingleflight,
    events: Arc<CoreEventBus>,
}

type SqliteSlot = Arc<Mutex<Option<OfflineRepository>>>;

#[derive(Clone)]
struct SqliteBinding {
    slot: SqliteSlot,
    expected_identity: Option<Arc<str>>,
}

impl Repository {
    #[must_use]
    pub(crate) fn new(events: Arc<CoreEventBus>) -> Self {
        Self {
            sqlite: Mutex::default(),
            account_fence: Arc::default(),
            memory: MemoryOnlyStore::new(),
            singleflight: QuerySingleflight::new(),
            events,
        }
    }

    #[cfg(any(test, feature = "test-support"))]
    pub(crate) fn bind_sqlite(&self, repo: OfflineRepository, owner: Option<Arc<str>>) {
        self.attach_shared_sqlite(Arc::new(Mutex::new(Some(repo))), owner);
    }

    pub(crate) fn attach_shared_sqlite(
        &self,
        slot: SqliteSlot,
        expected_identity: Option<Arc<str>>,
    ) {
        let mut binding = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let changed = binding.as_ref().is_none_or(|current| {
            !Arc::ptr_eq(&current.slot, &slot) || current.expected_identity != expected_identity
        });
        *binding = Some(SqliteBinding {
            slot,
            expected_identity,
        });
        if changed {
            self.clear_memory();
        }
    }

    pub(crate) fn expected_identity(&self) -> Option<Arc<str>> {
        self.sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .as_ref()
            .and_then(|binding| binding.expected_identity.clone())
    }

    pub(crate) fn identify_bound_sqlite(&self, school_id: &str) {
        let mut binding = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(binding) = binding.as_mut()
            && binding.expected_identity.is_none()
        {
            binding.expected_identity = Some(Arc::from(school_id));
        }
    }

    pub(crate) fn unbind_sqlite(&self) {
        let binding = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take();
        if let Some(binding) = binding {
            *binding
                .slot
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        }
        self.clear_memory();
    }

    pub(crate) fn clear_memory(&self) {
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

    pub(crate) fn memory_generation(&self, domain: &str) -> MemoryReadGeneration {
        self.memory.generation(domain)
    }

    pub(crate) fn get_memory_json<T: serde::de::DeserializeOwned>(
        &self,
        key: &MemoryResourceKey,
        generation: MemoryReadGeneration,
        now: RealTimestamp,
    ) -> Option<T> {
        self.memory.get_json(key, generation, now)
    }

    pub(crate) fn put_memory_json<T: serde::Serialize>(
        &self,
        key: MemoryResourceKey,
        generation: MemoryReadGeneration,
        value: &T,
        ttl: Duration,
        now: RealTimestamp,
    ) {
        self.memory.put_json(key, generation, value, ttl, now);
    }

    pub(crate) fn with_sqlite<T>(
        &self,
        f: impl FnOnce(&mut OfflineRepository) -> CacheResult<T>,
    ) -> CacheResult<T> {
        self.with_sqlite_slot(|repo| f(repo.ok_or(CacheError::Unavailable)?))
    }

    fn with_sqlite_slot<T>(
        &self,
        f: impl FnOnce(Option<&mut OfflineRepository>) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let guard = self
            .account_fence
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let binding = self
            .sqlite
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let Some(binding) = binding else {
            let _permit = guard
                .as_ref()
                .map(AccountFence::acquire)
                .transpose()
                .map_err(|_| CacheError::Superseded)?;
            return f(None);
        };
        let mut slot = binding
            .slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let _permit = guard
            .as_ref()
            .map(AccountFence::acquire)
            .transpose()
            .map_err(|_| CacheError::Superseded)?;
        f(Some(slot.as_mut().ok_or(CacheError::Superseded)?))
    }

    /// 登出前先持久化失活 SQLite 账号栅栏（递增 `epoch` 与 `mutation_seq` 并置 `active = false`）。
    pub(crate) fn deactivate_sqlite(&self) -> CacheResult<()> {
        self.with_sqlite_slot(|repo| repo.map_or(Ok(()), OfflineRepository::deactivate))
    }

    pub(crate) fn begin_fence(&self) -> CacheResult<Option<ReadFence>> {
        self.with_sqlite_slot(|repo| repo.map(OfflineRepository::begin_fence).transpose())
    }

    pub(crate) fn read_cache(
        &self,
        scope: &CacheScope,
        now_secs: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        self.with_sqlite(|repo| repo.read(scope, now_secs))
    }

    pub(crate) fn read_cache_with_fence(
        &self,
        fence: &ReadFence,
        scope: &CacheScope,
        now_secs: i64,
    ) -> CacheResult<Option<CacheRecord>> {
        self.with_sqlite(|repo| repo.read_with_fence(fence, scope, now_secs))
    }

    pub(crate) fn publish_or_commit(
        &self,
        fence: &ReadFence,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        mode: CacheWriteMode,
    ) -> CacheResult<CommitOutcome> {
        self.with_sqlite(|repo| repo.commit_with_fence(fence, scope, payload, observation, mode))
    }

    pub(crate) fn publish_current_spoc(
        &self,
        fence: &ReadFence,
        scope: &CacheScope,
        payload: CachePayload,
        observation: CacheObservation,
        mode: CacheWriteMode,
    ) -> CacheResult<CommitOutcome> {
        self.with_sqlite(|repo| {
            repo.commit_current_spoc_with_fence(fence, scope, payload, observation, mode)
        })
    }

    pub(crate) fn modify_with_fence(
        &self,
        fence: &ReadFence,
        scope: &CacheScope,
        observation: CacheObservation,
        mode: CacheWriteMode,
        modify: impl FnOnce(Option<&CacheRecord>) -> CacheResult<Option<CachePayload>>,
    ) -> CacheResult<CommitOutcome> {
        self.with_sqlite(|repo| repo.modify_with_fence(fence, scope, observation, mode, modify))
    }

    /// 写后原子失效：`QuerySingleflight` 取消同域在途 + 内存清除 + SQLite 水位推进 `mutation_seq`。
    pub(crate) fn invalidate(
        &self,
        _route: crate::domain::ConnectionMode,
        impacts: &[CacheInvalidation],
        extra_queries: &[CacheQuery],
        domains: &[&'static str],
    ) -> CacheResult<u64> {
        for domain in domains {
            self.singleflight.cancel_domain(domain);
            self.memory.invalidate_domain(domain);
        }
        self.with_sqlite_slot(|repo| {
            let Some(repo) = repo else {
                return Ok(0);
            };
            repo.invalidate_batch(impacts, extra_queries)
                .map(|(seq, _)| seq)
        })
    }

    #[cfg(any(test, feature = "test-support"))]
    pub(crate) fn current_mutation_seq(&self) -> CacheResult<u64> {
        self.with_sqlite(|repo| repo.mutation_seq())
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
