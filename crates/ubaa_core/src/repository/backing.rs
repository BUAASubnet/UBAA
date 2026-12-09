//! 存储后端分级：`SqliteBacked`（AES-GCM 持久）与 `MemoryOnly`（有界纯内存临时状态）。

use std::collections::{BTreeMap, VecDeque};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use crate::cache::CacheQuery;

/// 缓存资源持久化策略分级。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) enum BackingMode {
    SqliteBacked,
    MemoryOnly,
}

impl BackingMode {
    #[must_use]
    pub(crate) const fn for_cache_query(query: &CacheQuery) -> Self {
        match query {
            CacheQuery::LibBookLibraries { .. }
            | CacheQuery::LibBookAreas { .. }
            | CacheQuery::LibBookAreaDetail { .. }
            | CacheQuery::LibBookSeats { .. }
            | CacheQuery::LibBookBookings { .. }
            | CacheQuery::CgyyDay { .. }
            | CacheQuery::Classrooms { .. }
            | CacheQuery::BykcCourses { .. }
            | CacheQuery::BykcDetail { .. }
            | CacheQuery::YgdkRecordsSelection
            | CacheQuery::YgdkRecords { .. }
            | CacheQuery::ScheduleImport { .. } => Self::MemoryOnly,
            CacheQuery::ImportedSchedules
            | CacheQuery::MaskedProfile
            | CacheQuery::DisplayProfile
            | CacheQuery::EvaluationCurrent
            | CacheQuery::ScheduleToday { .. }
            | CacheQuery::ScheduleWeek { .. }
            | CacheQuery::CgyySites
            | CacheQuery::CgyyPurposes
            | CacheQuery::CgyyOrders { .. }
            | CacheQuery::CgyyDetail { .. }
            | CacheQuery::BykcProfile
            | CacheQuery::BykcChosen
            | CacheQuery::BykcStatistics
            | CacheQuery::ScheduleTerms
            | CacheQuery::ExamTerms
            | CacheQuery::ScheduleWeeks { .. }
            | CacheQuery::Exams { .. }
            | CacheQuery::Grades { .. }
            | CacheQuery::GradesOverview
            | CacheQuery::GradeScoreBaseline { .. }
            | CacheQuery::JudgeLinkOverrides { .. }
            | CacheQuery::SigninToday { .. }
            | CacheQuery::SpocSelection
            | CacheQuery::SpocTerm { .. }
            | CacheQuery::SpocPage { .. }
            | CacheQuery::SpocDetail { .. }
            | CacheQuery::YgdkOverviewSelection { .. }
            | CacheQuery::YgdkOverviewPeriod { .. }
            | CacheQuery::JudgeCourses
            | CacheQuery::JudgeCourseReview { .. }
            | CacheQuery::JudgeAssignments { .. }
            | CacheQuery::JudgeSummaries { .. }
            | CacheQuery::JudgeDetail { .. }
            | CacheQuery::CampusProfile
            | CacheQuery::CampusMetrics
            | CacheQuery::NetworkUsage
            | CacheQuery::FinanceIncomes => Self::SqliteBacked,
        }
    }
}

/// 纯内存有界缓存键（绝不写入 SQLite 业务库）。
#[derive(Clone, Debug, Eq, Ord, PartialEq, PartialOrd)]
pub(crate) struct MemoryResourceKey {
    pub(crate) domain: &'static str,
    pub(crate) key: String,
}

impl MemoryResourceKey {
    #[must_use]
    pub(crate) fn new(domain: &'static str, key: impl Into<String>) -> Self {
        Self {
            domain,
            key: key.into(),
        }
    }
}

const MAX_MEMORY_ENTRIES: usize = 256;

struct MemoryEntry {
    bytes: Vec<u8>,
    expires_at: Instant,
}

/// 有界纯内存只读缓冲（`MemoryOnly`），用于云盘列表、云打印任务、iHome、杭州临时接口等。
#[derive(Default)]
pub(crate) struct MemoryOnlyStore {
    inner: Mutex<MemoryStoreInner>,
}

#[derive(Default)]
struct MemoryStoreInner {
    entries: BTreeMap<MemoryResourceKey, MemoryEntry>,
    order: VecDeque<MemoryResourceKey>,
    epoch: u64,
    domains: BTreeMap<&'static str, u64>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub(crate) struct MemoryReadGeneration {
    epoch: u64,
    domain: u64,
}

impl MemoryStoreInner {
    fn generation(&self, domain: &str) -> MemoryReadGeneration {
        MemoryReadGeneration {
            epoch: self.epoch,
            domain: self.domains.get(domain).copied().unwrap_or_default(),
        }
    }
}

impl MemoryOnlyStore {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn get_json<T: serde::de::DeserializeOwned>(
        &self,
        key: &MemoryResourceKey,
        generation: MemoryReadGeneration,
        now: Instant,
    ) -> Option<T> {
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if guard.generation(key.domain) != generation {
            return None;
        }
        guard.entries.retain(|_, entry| entry.expires_at > now);
        let entry = guard.entries.get(key)?;
        serde_json::from_slice(&entry.bytes).ok()
    }

    pub(crate) fn put_json<T: serde::Serialize>(
        &self,
        key: MemoryResourceKey,
        generation: MemoryReadGeneration,
        value: &T,
        ttl: Duration,
        now: Instant,
    ) {
        let Ok(bytes) = serde_json::to_vec(value) else {
            return;
        };
        let Some(expires_at) = now.checked_add(ttl) else {
            return;
        };
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if guard.generation(key.domain) != generation {
            return;
        }
        guard.entries.retain(|_, entry| entry.expires_at > now);
        while guard.entries.len() >= MAX_MEMORY_ENTRIES {
            let Some(oldest) = guard.order.pop_front() else {
                break;
            };
            guard.entries.remove(&oldest);
        }
        guard.order.retain(|item| item != &key);
        guard.order.push_back(key.clone());
        guard.entries.insert(key, MemoryEntry { bytes, expires_at });
    }

    pub(crate) fn generation(&self, domain: &str) -> MemoryReadGeneration {
        self.inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .generation(domain)
    }

    pub(crate) fn invalidate_domain(&self, domain: &'static str) {
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let generation = guard.domains.entry(domain).or_default();
        *generation = generation.wrapping_add(1);
        guard.entries.retain(|k, _| k.domain != domain);
        guard.order.retain(|k| k.domain != domain);
    }

    pub(crate) fn clear(&self) {
        let mut guard = self
            .inner
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        guard.entries.clear();
        guard.order.clear();
        guard.domains.clear();
        guard.epoch = guard.epoch.wrapping_add(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 内存数据只接受当前账号与业务代次发布() {
        let store = MemoryOnlyStore::new();
        let key = MemoryResourceKey::new("ihome", "config");
        let other = MemoryResourceKey::new("other", "config");
        let initial = store.generation("ihome");
        let unrelated = store.generation("other");
        let now = Instant::now();
        let ttl = Duration::from_secs(60);
        store.put_json(key.clone(), initial, &1, ttl, now);
        store.put_json(other.clone(), unrelated, &2, ttl, now);

        store.invalidate_domain("ihome");
        let after_write = store.generation("ihome");
        store.put_json(key.clone(), initial, &3, ttl, now);
        assert_eq!(store.get_json::<u32>(&key, after_write, now), None);
        assert_eq!(store.get_json::<u32>(&other, unrelated, now), Some(2));

        store.clear();
        store.put_json(key.clone(), after_write, &4, ttl, now);
        assert_eq!(
            store.get_json::<u32>(&key, store.generation("ihome"), now),
            None
        );
    }
}
