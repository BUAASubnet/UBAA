use super::{CacheError, SyncStore, UbaaClient};
use crate::{
    cache::{
        CacheObservation, CachePayload, CacheQuery, CacheResult, CacheScope, CacheWriteMode,
        CachedSemesterSchedule,
    },
    domain::ConnectionMode,
    sync::SyncDomain::ImportedSchedules,
};
use std::collections::BTreeMap;
impl UbaaClient {
    /// 每学期独立比较原始导入时间，回填时保留完整观测记录。
    /// # Errors
    /// 账号不匹配、缓存无效或写入失败。
    pub fn sync_imported_schedules_with_cache(&self, store: &SyncStore) -> CacheResult<()> {
        if !store.matches_sync_guard(self.account_fence().as_ref()) {
            return Err(CacheError::Superseded);
        }
        self.repository.with_sqlite_slot(|slot| {
            let Some(repo) = slot else { return Ok(()) };
            if repo.account_alias() != store.account_alias() {
                return Err(CacheError::Superseded);
            }
            let scope = CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::ImportedSchedules,
            };
            let fence = repo.begin_fence()?;
            let now = chrono::Utc::now().timestamp();
            let record = repo.read(&scope, now)?;
            let local = match record.as_ref().map(|r| &r.payload) {
                Some(CachePayload::ImportedSchedules(v)) => v.as_slice(),
                None => &[],
                _ => return Err(CacheError::Corrupt),
            };
            let mut terms = BTreeMap::<String, CachedSemesterSchedule>::new();
            let mut versions = BTreeMap::new();
            for row in store.list_kv(ImportedSchedules)? {
                if let Some(text) = row.value_json {
                    let value: CachedSemesterSchedule =
                        serde_json::from_str(&text).map_err(|_| CacheError::Corrupt)?;
                    terms.insert(value.term_code.clone(), value);
                }
                versions.insert(row.key, row.version.updated_at);
            }
            for value in local {
                let key = format!("schedule.{}", value.term_code);
                let at = value
                    .fetched_at
                    .checked_mul(1000)
                    .ok_or(CacheError::Capacity)?;
                if versions.get(&key).is_none_or(|v| at > *v)
                    && terms.get(&value.term_code) != Some(value)
                {
                    let text = serde_json::to_string(value).map_err(|_| CacheError::Corrupt)?;
                    store.set_kv(ImportedSchedules, &key, Some(text), at)?;
                    terms.insert(value.term_code.clone(), value.clone());
                }
            }
            if local.len() != terms.len()
                || local.iter().any(|s| terms.get(&s.term_code) != Some(s))
            {
                let source_at = terms.values().map(|s| s.fetched_at).max().unwrap_or(now);
                let _ = repo.commit_with_fence(
                    &fence,
                    &scope,
                    CachePayload::ImportedSchedules(terms.into_values().collect()),
                    CacheObservation {
                        source_at,
                        attempted_at: now,
                    },
                    CacheWriteMode::ReplaceComplete,
                )?;
            }
            Ok(())
        })
    }
}
