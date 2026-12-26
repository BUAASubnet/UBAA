//! 路线内存缓存共用的 TTL 与容量辅助。

use std::collections::HashMap;
use std::hash::Hash;
use std::time::Duration;

use crate::domain::{Assignment, Course, JudgeAssignmentDetail};
use crate::time::RealTimestamp;

pub(super) struct TimedEntry<T> {
    pub(super) value: T,
    pub(super) cached_at: RealTimestamp,
}

pub(super) fn insert_bounded<K, V>(
    map: &mut HashMap<K, TimedEntry<V>>,
    key: K,
    value: V,
    now: RealTimestamp,
    limit: usize,
) where
    K: Clone + Eq + Hash,
{
    if !map.contains_key(&key)
        && map.len() >= limit
        && let Some(oldest) = map
            .iter()
            .max_by_key(|(_, entry)| {
                now.real_elapsed_since(entry.cached_at)
                    .unwrap_or(Duration::MAX)
            })
            .map(|(key, _)| key.clone())
    {
        map.remove(&oldest);
    }
    map.insert(
        key,
        TimedEntry {
            value,
            cached_at: now,
        },
    );
}

/// Judge 课程下的作业集合及解析统计。
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) struct AssignmentList {
    pub(crate) assignments: Vec<Assignment>,
    pub(crate) raw_anchor_count: usize,
}

impl AssignmentList {
    pub(crate) fn filtered_unique_count(&self) -> usize {
        self.assignments.len()
    }
}

pub(crate) const JUDGE_ASSIGNMENT_CACHE_LIMIT: usize = 128;
pub(crate) const JUDGE_DETAIL_CACHE_LIMIT: usize = 1_024;

#[derive(Default)]
struct JudgeCache {
    courses: Option<TimedEntry<Vec<Course>>>,
    assignments: HashMap<String, TimedEntry<AssignmentList>>,
    details: HashMap<(String, String), TimedEntry<JudgeAssignmentDetail>>,
}

/// 路线/客户端拥有的 Judge 短期缓存。
#[derive(Default)]
pub(crate) struct JudgeState {
    invalidations: std::sync::atomic::AtomicU64,
    cache: std::sync::Mutex<JudgeCache>,
}

impl JudgeState {
    pub(crate) fn generation(&self) -> u64 {
        self.invalidations
            .load(std::sync::atomic::Ordering::Acquire)
    }

    pub(crate) fn courses(
        &self,
        generation: u64,
        now: RealTimestamp,
        ttl: Duration,
    ) -> Option<Vec<Course>> {
        let mut cache = self.cache();
        if self.generation() != generation {
            return None;
        }
        if cache
            .courses
            .as_ref()
            .is_some_and(|entry| entry.cached_at.is_expired_at(now, ttl))
        {
            cache.courses = None;
        }
        cache.courses.as_ref().map(|entry| entry.value.clone())
    }

    pub(crate) fn store_courses(
        &self,
        generation: u64,
        courses: Vec<Course>,
        now: RealTimestamp,
    ) -> bool {
        let mut cache = self.cache();
        if self.generation() != generation {
            return false;
        }
        cache.courses = (!courses.is_empty()).then_some(TimedEntry {
            value: courses,
            cached_at: now,
        });
        true
    }

    pub(crate) fn assignments(
        &self,
        generation: u64,
        course_id: &str,
        now: RealTimestamp,
        ttl: Duration,
    ) -> Option<AssignmentList> {
        let mut cache = self.cache();
        if self.generation() != generation {
            return None;
        }
        cache
            .assignments
            .retain(|_, entry| !entry.cached_at.is_expired_at(now, ttl));
        cache
            .assignments
            .get(course_id)
            .map(|entry| entry.value.clone())
    }

    pub(crate) fn store_assignments(
        &self,
        generation: u64,
        course_id: &str,
        assignments: AssignmentList,
        now: RealTimestamp,
    ) -> bool {
        let mut cache = self.cache();
        if self.generation() != generation {
            return false;
        }
        if assignments.assignments.is_empty() {
            cache.assignments.remove(course_id);
            return true;
        }
        insert_bounded(
            &mut cache.assignments,
            course_id.to_string(),
            assignments,
            now,
            JUDGE_ASSIGNMENT_CACHE_LIMIT,
        );
        true
    }

    pub(crate) fn detail(
        &self,
        generation: u64,
        course_id: &str,
        assignment_id: &str,
        now: RealTimestamp,
        ttl: Duration,
    ) -> Option<JudgeAssignmentDetail> {
        let mut cache = self.cache();
        if self.generation() != generation {
            return None;
        }
        cache
            .details
            .retain(|_, entry| !entry.cached_at.is_expired_at(now, ttl));
        cache
            .details
            .get(&(course_id.to_string(), assignment_id.to_string()))
            .map(|entry| entry.value.clone())
    }

    pub(crate) fn store_detail(
        &self,
        generation: u64,
        course_id: &str,
        assignment_id: &str,
        detail: JudgeAssignmentDetail,
        now: RealTimestamp,
    ) -> bool {
        let mut cache = self.cache();
        if self.generation() != generation {
            return false;
        }
        insert_bounded(
            &mut cache.details,
            (course_id.to_string(), assignment_id.to_string()),
            detail,
            now,
            JUDGE_DETAIL_CACHE_LIMIT,
        );
        true
    }

    pub(crate) fn clear(&self) {
        self.invalidations
            .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
        *self.cache() = JudgeCache::default();
    }

    fn cache(&self) -> std::sync::MutexGuard<'_, JudgeCache> {
        self.cache
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    #[cfg(test)]
    pub(crate) fn cache_counts(&self) -> (usize, usize, usize) {
        let cache = self.cache();
        (
            usize::from(cache.courses.is_some()),
            cache.assignments.len(),
            cache.details.len(),
        )
    }
}

impl std::fmt::Debug for JudgeState {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let cache = self.cache();
        formatter
            .debug_struct("JudgeState")
            .field("generation", &self.generation())
            .field("courses_cached", &cache.courses.is_some())
            .field("assignment_cache_entries", &cache.assignments.len())
            .field("detail_cache_entries", &cache.details.len())
            .finish()
    }
}

#[cfg(test)]
mod tests {
    use std::collections::HashMap;
    use std::time::{Duration, Instant, SystemTime};

    use super::{RealTimestamp, insert_bounded};

    #[test]
    fn bounded_insert_evicts_only_the_unique_oldest_and_updates_existing_keys() {
        let mono = Instant::now();
        let wall = SystemTime::now();
        let at = |seconds| {
            let elapsed = Duration::from_secs(seconds);
            RealTimestamp::from_parts(mono + elapsed, wall + elapsed)
        };
        let mut map = HashMap::new();
        insert_bounded(&mut map, "old", 1, at(0), 2);
        insert_bounded(&mut map, "new", 2, at(1), 2);
        insert_bounded(&mut map, "new", 3, at(2), 2);
        assert_eq!(map.len(), 2);
        assert!(map.contains_key("old"));
        assert_eq!(map["new"].value, 3);

        insert_bounded(&mut map, "latest", 4, at(3), 2);
        assert_eq!(map.len(), 2);
        assert!(map.contains_key("new"));
        assert!(map.contains_key("latest"));
        assert_eq!(
            at(3).real_elapsed_since(map["latest"].cached_at),
            Some(Duration::ZERO)
        );
    }
}
