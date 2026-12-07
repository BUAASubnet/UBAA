use std::collections::HashMap;

use super::CacheRecord;

#[cfg(test)]
pub(super) const MAX_MEMORY_ENTRIES: usize = 256;
#[cfg(not(test))]
const MAX_MEMORY_ENTRIES: usize = 256;
const MEMORY_ENTRY_TTL_SECS: i64 = 15 * 60;

#[derive(Clone)]
struct MemoryCacheEntry {
    record: CacheRecord,
    written_seq: u64,
    last_accessed_seq: u64,
    expires_at: i64,
}

#[derive(Default)]
pub(super) struct MemoryEntries {
    entries: HashMap<Vec<u8>, MemoryCacheEntry>,
    next_access_seq: u64,
}

impl MemoryEntries {
    fn purge_expired(&mut self, now: i64) {
        self.entries.retain(|_, entry| entry.expires_at > now);
    }

    fn bump_seq(&mut self) -> u64 {
        self.next_access_seq = self.next_access_seq.wrapping_add(1);
        self.next_access_seq
    }

    pub(super) fn peek_record(&self, key: &[u8], now: i64) -> Option<CacheRecord> {
        self.entries
            .get(key)
            .filter(|entry| entry.expires_at > now)
            .map(|entry| entry.record.clone())
    }

    pub(super) fn get_for_read(&mut self, key: &[u8], now: i64) -> Option<(CacheRecord, u64)> {
        if self
            .entries
            .get(key)
            .is_some_and(|entry| entry.expires_at <= now)
        {
            self.entries.remove(key);
            return None;
        }
        let seq = self.bump_seq();
        let entry = self.entries.get_mut(key)?;
        entry.last_accessed_seq = seq;
        entry.expires_at = now.saturating_add(MEMORY_ENTRY_TTL_SECS);
        Some((entry.record.clone(), entry.written_seq))
    }

    pub(super) fn insert(&mut self, key: Vec<u8>, record: CacheRecord, written_seq: u64, now: i64) {
        self.purge_expired(now);
        if !self.entries.contains_key(&key) {
            while self.entries.len() >= MAX_MEMORY_ENTRIES {
                let Some(lru_key) = self
                    .entries
                    .iter()
                    .min_by_key(|(_, entry)| entry.last_accessed_seq)
                    .map(|(k, _)| k.clone())
                else {
                    break;
                };
                self.entries.remove(&lru_key);
            }
        }
        let seq = self.bump_seq();
        self.entries.insert(
            key,
            MemoryCacheEntry {
                record,
                written_seq,
                last_accessed_seq: seq,
                expires_at: now.saturating_add(MEMORY_ENTRY_TTL_SECS),
            },
        );
    }

    pub(super) fn mark_failed(&mut self, key: &[u8], now: i64) {
        if let Some(entry) = self.entries.get_mut(key) {
            entry.record.last_attempt_at = now;
            entry.record.last_attempt_succeeded = false;
        }
    }

    pub(super) fn remove(&mut self, key: &[u8]) {
        self.entries.remove(key);
    }

    pub(super) fn clear(&mut self) {
        self.entries.clear();
    }

    pub(super) fn retain_matching(&mut self, mut keep: impl FnMut(&CacheRecord) -> bool) -> u64 {
        let before = self.entries.len();
        self.entries.retain(|_, entry| keep(&entry.record));
        u64::try_from(before.saturating_sub(self.entries.len())).unwrap_or(u64::MAX)
    }

    #[cfg(test)]
    pub(super) fn len(&self) -> usize {
        self.entries.len()
    }
}
