//! 独立本地缓存出口与明确绑定账号的在线读取，不持本地事务等待网络。
use super::UbaaClient;
use crate::cache::{
    AccountKey, CacheError, CacheLimits, CacheQuery, CacheRecord, CacheResult, CacheScope,
    OfflineRepository,
};
use crate::domain::ConnectionMode;
use std::{
    path::Path,
    sync::{Arc, Mutex},
};

mod grade_baseline;

/// 与网络客户端锁独立的账号缓存句柄。格式化不会泄露账号或材料。
#[derive(Clone)]
pub struct OfflineCache {
    repository: Arc<Mutex<Option<OfflineRepository>>>,
    pub(super) expected_identity: Arc<str>,
    account_alias: Arc<str>,
    pub(super) guard: Option<super::AccountFence>,
}
impl OfflineCache {
    /// # Errors
    /// 账号已撤销或句柄已关闭。
    pub fn user_db(&self) -> CacheResult<crate::sync::UserDb> {
        self.repository(|repo| {
            let user = repo.user.clone();
            Ok(if let Some(guard) = &self.guard {
                user.with_account_fence(guard.clone())
            } else {
                user
            })
        })
    }
    /// 在固定共享身份的短提交边界内打开缓存。
    ///
    /// # Errors
    /// 原持久身份已撤销或存储不可用时返回稳定本地错误。
    pub fn open_shared(
        root: &Path,
        account: &str,
        identity: &str,
        key: &AccountKey,
        limits: CacheLimits,
        guard: super::AccountFence,
    ) -> CacheResult<Self> {
        guard.check().map_err(|_| CacheError::Superseded)?;
        let cache = Self::open(root, account, identity, key, limits)?;
        Ok(cache.with_account_fence(guard))
    }
    /// 返回绑定固定账号代次的新句柄，原句柄保持原归属。
    #[must_use]
    pub fn with_account_fence(mut self, guard: super::AccountFence) -> Self {
        self.guard = Some(guard);
        self
    }
    #[must_use]
    pub fn account_alias(&self) -> &str {
        &self.account_alias
    }
    /// 打开已由安全账号索引确认归属的私有缓存。
    ///
    /// # Errors
    /// 账号、私有存储或密钥无效时返回稳定缓存错误。
    pub fn open(
        root: &Path,
        account_id: &str,
        expected_identity: &str,
        key: &AccountKey,
        limits: CacheLimits,
    ) -> CacheResult<Self> {
        if expected_identity.trim().is_empty() || expected_identity.len() > 128 {
            return Err(CacheError::InvalidInput);
        }
        Ok(Self {
            repository: Arc::new(Mutex::new(Some(OfflineRepository::open(
                root, account_id, key, limits,
            )?))),
            expected_identity: Arc::from(expected_identity.trim()),
            account_alias: Arc::from(account_id.to_ascii_lowercase()),
            guard: None,
        })
    }
    /// 释放当前句柄及其 clone 的本进程仓库，保留数据库与其他进程句柄。
    ///
    /// # Errors
    /// 本地同步锁不可用时返回存储错误。
    pub fn close(&self) -> CacheResult<()> {
        if let Some(repo) = self
            .repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?
            .take()
        {
            repo.user.close()?;
        }
        Ok(())
    }
    /// 本地精确范围读取，不校验网络认证也不获取客户端锁。
    ///
    /// # Errors
    /// 账号已关闭、记录损坏或存储不可用时返回错误。
    pub fn read(&self, scope: &CacheScope, now: i64) -> CacheResult<Option<CacheRecord>> {
        self.repository(|repository| repository.read(scope, now))
    }

    /// 先关闭缓存，再执行学校注销；阻止已发送读取回写。
    ///
    /// # Errors
    /// 持久栅栏失败时不能宣称退出成功。
    pub fn deactivate(&self) -> CacheResult<()> {
        self.repository(OfflineRepository::deactivate)
    }
    /// 显式重新登录且确认身份后重新开放内容，不恢复旧 ticket。
    ///
    /// # Errors
    /// 存储不可用时返回错误。
    pub fn activate(&self) -> CacheResult<()> {
        self.repository(OfflineRepository::activate)
    }
    /// 清理内容与在途 ticket，保持账号是否已关闭的状态。
    ///
    /// # Errors
    /// 存储失败时返回错误，原事务回滚。
    pub fn clear(&self) -> CacheResult<()> {
        self.repository(OfflineRepository::clear)
    }
    /// 仅使当前账号指定路线的关联缓存失效，不获取网络锁或触发学校写入。
    ///
    /// # Errors
    /// 仓库、影响范围或事务无效时返回缓存错误；不能据此更改学校提交结果。
    pub fn invalidate(
        &self,
        route: ConnectionMode,
        impact: &super::CacheInvalidation,
    ) -> CacheResult<super::CacheInvalidationReport> {
        self.repository(|repository| repository.invalidate(route, impact))
    }
    /// 返回当前账号的数值用量，不读取业务正文。
    ///
    /// # Errors
    /// 旧句柄、账号关闭和存储失败按缓存类别返回。
    pub fn usage(&self) -> CacheResult<super::CacheUsage> {
        self.repository(OfflineRepository::usage)
    }
    // 只串行化校历网络刷新。缓存读取、清理和关闭直接使用仓库锁。
    pub(super) fn repository<T>(
        &self,
        operation: impl FnOnce(&mut OfflineRepository) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let mut repository = self
            .repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?;
        crate::facade::AccountFence::check_delivery(self.guard.as_ref())
            .map_err(|_| CacheError::Superseded)?;
        operation(repository.as_mut().ok_or(CacheError::Superseded)?)
    }

    /// 读取完整导入中的精确学期、周次或日期。
    ///
    /// # Errors
    /// 账号不可用、范围无效或缓存损坏时返回缓存错误。
    pub fn read_imported_schedule(
        &self,
        route: ConnectionMode,
        query: CacheQuery,
    ) -> CacheResult<Option<crate::cache::CacheRecord>> {
        self.repository(|repo| {
            repo.read_imported_schedule(route, query, chrono::Utc::now().timestamp())
        })
    }

    #[cfg(test)]
    pub(crate) fn decrypt_count(&self) -> usize {
        self.repository(|repository| Ok(repository.decrypt_count()))
            .unwrap_or(0)
    }

    pub(crate) fn attach_to_repository(&self, target: &crate::repository::Repository) {
        target.attach_shared_sqlite(
            Arc::clone(&self.repository),
            Some(Arc::clone(&self.expected_identity)),
        );
    }
}

impl UbaaClient {
    /// # Errors
    /// 账号已退出或仓库不可用。
    pub fn read_judge_overrides(&self, term: &str) -> CacheResult<Vec<String>> {
        self.repository.with_sqlite(|repo| {
            repo.begin_fence()?;
            Ok(repo
                .user
                .list_kv(crate::sync::SyncDomain::Preferences)?
                .into_iter()
                .filter_map(|e| {
                    let (t, id) = crate::sync::kv_sync::judge_parts(&e.key)?;
                    (t == term && e.value_json.as_deref() == Some("false")).then(|| id.to_owned())
                })
                .collect())
        })
    }
    /// # Errors
    /// 学期、课程编号无效或账号已退出。
    pub fn set_judge_link(&self, term: &str, id: &str, linked: bool) -> CacheResult<()> {
        if term.contains('.') {
            return Err(CacheError::InvalidInput);
        }
        let key = format!("{}{term}.{id}", crate::sync::kv_sync::JUDGE_PREFIX);
        self.repository.with_sqlite(|repo| {
            repo.begin_fence()?;
            repo.user.set_kv(
                crate::sync::SyncDomain::Preferences,
                &key,
                Some(linked.to_string()),
                chrono::Utc::now().timestamp_millis(),
            )
        })
    }
}
pub use grade_baseline::{ChangedGradeScore, GradeComparison, GradeScoreNotice};
