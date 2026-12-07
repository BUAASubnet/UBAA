use super::{
    CacheError, CachePayload, CacheQuery, CacheResult, CacheScope, OfflineCache, UbaaClient,
};
use crate::cache::{CacheObservation, CacheWriteMode, OfflineRepository};
use crate::domain::ConnectionMode;
use std::collections::BTreeSet;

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

impl OfflineCache {
    /// 读取本账号本学期取消关联的希冀课程编号。
    ///
    /// # Errors
    /// 学期无效、账号已退出或仓库不可用时返回缓存错误。
    pub fn read_judge_overrides(&self, term: &str) -> CacheResult<Vec<String>> {
        self.repository(|repo| {
            Ok(read(repo, &scope(term), chrono::Utc::now().timestamp())?
                .into_iter()
                .collect())
        })
    }

    /// 在同一本地锁中更新取消关联集合，恢复关联时移除编号。
    ///
    /// # Errors
    /// 范围无效、账号关闭或写入失败时返回缓存错误。
    pub fn set_judge_link(&self, term: &str, id: &str, linked: bool) -> CacheResult<()> {
        if id.trim().is_empty() || id.len() > 1024 {
            return Err(CacheError::InvalidInput);
        }
        self.repository(|repo| set_link(repo, term, id, linked))
    }
}

fn set_link(repo: &mut OfflineRepository, term: &str, id: &str, linked: bool) -> CacheResult<()> {
    if id.trim().is_empty() || id.len() > 1024 {
        return Err(CacheError::InvalidInput);
    }
    let scope = scope(term);
    let now = chrono::Utc::now().timestamp();
    let fence = repo.begin_fence()?;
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
        self.repository
            .with_sqlite(|repo| set_link(repo, term, id, linked))
    }
}
