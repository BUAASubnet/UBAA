use super::{CacheError, CachePayload, CacheQuery, CacheResult, CacheScope, UbaaClient};
use crate::cache::{CacheObservation, CacheWriteMode, OfflineRepository};
use crate::domain::ConnectionMode;
use crate::facade::AccountFence;
use crate::sync::{
    SyncDomain::Preferences,
    SyncStore,
    kv_sync::{JUDGE_PREFIX, judge_parts},
};
use std::collections::{BTreeMap, BTreeSet};

fn judge_key(term: &str, id: &str) -> CacheResult<String> {
    if term.contains('.') {
        return Err(CacheError::InvalidInput);
    }
    Ok(format!("{JUDGE_PREFIX}{term}.{id}"))
}

fn scope(term: &str) -> CacheScope {
    CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::JudgeLinkOverrides { term: term.into() },
    }
}

fn read(
    repo: &mut OfflineRepository,
    scope: &CacheScope,
    now: i64,
) -> CacheResult<BTreeSet<String>> {
    match repo.read(scope, now) {
        Ok(Some(record)) => {
            if let CachePayload::JudgeLinkOverrides { unlinked, .. } = record.payload {
                Ok(unlinked)
            } else {
                Err(CacheError::Corrupt)
            }
        }
        Ok(None) | Err(CacheError::Corrupt) => Ok(BTreeSet::new()),
        Err(error) => Err(error),
    }
}

fn set_link(
    repo: &mut OfflineRepository,
    term: &str,
    id: &str,
    linked: bool,
    guard: Option<AccountFence>,
) -> CacheResult<()> {
    if id.trim().is_empty() || id.len() > 1024 {
        return Err(CacheError::InvalidInput);
    }
    let scope = scope(term);
    let now = chrono::Utc::now().timestamp();
    let fence = repo.begin_fence()?;
    scope.validate()?;
    let root = repo
        .path()
        .parent()
        .and_then(std::path::Path::parent)
        .ok_or(CacheError::Unavailable)?;
    let alias = repo.account_alias();
    // 尚未建立同步库的账号继续只使用原加密缓存。
    if root
        .join("sync")
        .join(format!("{alias}.sqlite"))
        .try_exists()
        .map_err(|_| CacheError::Unavailable)?
    {
        let mut store = SyncStore::open(root, alias)?;
        if let Some(fence) = guard {
            store = store.with_account_fence(fence);
        }
        store.set_kv(
            Preferences,
            &judge_key(term, id)?,
            Some(linked.to_string()),
            chrono::Utc::now().timestamp_millis(),
        )?;
    }
    repo.modify_with_fence(
        &fence,
        &scope,
        CacheObservation {
            source_at: now,
            attempted_at: now,
        },
        CacheWriteMode::ReplaceComplete,
        |current| {
            let mut unlinked = current
                .and_then(|record| {
                    if let CachePayload::JudgeLinkOverrides { unlinked, .. } = &record.payload {
                        Some(unlinked.clone())
                    } else {
                        None
                    }
                })
                .unwrap_or_default();
            let changed = if linked {
                unlinked.remove(id)
            } else {
                unlinked.insert(id.into())
            };
            Ok(changed.then(|| CachePayload::JudgeLinkOverrides {
                term: term.into(),
                unlinked,
            }))
        },
    )
    .map(|_| ())
}

impl UbaaClient {
    /// 读取统一仓储内当前账号的希冀覆盖。
    ///
    /// # Errors
    /// 账号版本失效、学期无效或仓库读取失败。
    pub fn read_judge_overrides(&self, term: &str) -> CacheResult<Vec<String>> {
        self.repository.with_sqlite(|repo| {
            Ok(read(repo, &scope(term), chrono::Utc::now().timestamp())?
                .into_iter()
                .collect())
        })
    }

    /// 更新统一仓储内当前账号的希冀关联。
    ///
    /// # Errors
    /// 账号版本失效、参数非法或仓库写入失败。
    pub fn set_judge_link(&self, term: &str, id: &str, linked: bool) -> CacheResult<()> {
        let guard = self.account_fence();
        self.repository
            .with_sqlite(|repo| set_link(repo, term, id, linked, guard))
    }
}

impl UbaaClient {
    /// 旧覆盖按基线导入，再把每个学期的胜出值投影到加密缓存。false 表示取消关联。
    /// # Errors
    /// 账号不匹配、覆盖无效或本地事务失败。
    pub fn sync_judge_link_overrides(&self, store: &SyncStore) -> CacheResult<()> {
        if !store.matches_sync_guard(self.account_fence().as_ref()) {
            return Err(CacheError::Superseded);
        }
        self.repository.with_sqlite_slot(|slot| {
            let Some(repo) = slot else { return Ok(()) };
            if repo.account_alias() != store.account_alias() {
                return Err(CacheError::Superseded);
            }
            store.import_judge_overrides(
                || {
                    repo.judge_unlinked()?
                        .into_iter()
                        .map(|(term, id)| judge_key(&term, &id))
                        .collect()
                },
                chrono::Utc::now().timestamp_millis(),
            )?;
            let mut terms = BTreeMap::<String, BTreeSet<String>>::new();
            for e in store.list_kv(Preferences)? {
                if let Some((term, id)) = judge_parts(&e.key) {
                    let unlinked = terms.entry(term.to_owned()).or_default();
                    if e.value_json.as_deref() == Some("false") {
                        unlinked.insert(id.to_owned());
                    }
                }
            }
            let now = chrono::Utc::now().timestamp();
            for (term, unlinked) in terms {
                let scope = scope(&term);
                if read(repo, &scope, now)? != unlinked {
                    let fence = repo.begin_fence()?;
                    let _ = repo.commit_with_fence(
                        &fence,
                        &scope,
                        CachePayload::JudgeLinkOverrides { term, unlinked },
                        CacheObservation {
                            source_at: now,
                            attempted_at: now,
                        },
                        CacheWriteMode::ReplaceComplete,
                    )?;
                }
            }
            Ok(())
        })
    }
}
