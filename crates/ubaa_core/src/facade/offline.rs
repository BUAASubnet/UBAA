//! 独立本地缓存出口与明确绑定账号的在线读取，不持本地事务等待网络。
use super::{
    RoutedError, UbaaClient, WriteReadbackHint, WriteReadbackOperation, WriteReadbackTicket,
};
use crate::cache::{
    CacheCompleteness, CacheError, CacheKey, CacheLimits, CachePayload, CacheQuery,
    CacheReadTicket, CacheRecord, CacheResult, CacheScope, OfflineRepository,
};
use crate::connection::RouteResolution;
use crate::domain::{ConnectionMode, ReadonlyFeature, TodayClass, UserProfile};
use std::{
    path::Path,
    sync::{Arc, Mutex},
};

mod grade_baseline;
mod judge_links;
mod refresh;
pub use refresh::CachedRefresh;
pub(super) use refresh::SharedProjection;

/// 开始一次可降级保存的缓存读取。
///
/// Inactive/Superseded 仍然是硬失败；其他存储错误只记录到保存结果，保持在线读取路径。
pub(crate) async fn begin_refresh_async(
    cache: &OfflineCache,
    scope: CacheScope,
) -> Result<(Option<CacheReadTicket>, Option<CacheError>), OfflineReadError> {
    let cache = cache.clone();
    if tokio::runtime::Handle::try_current().is_ok() {
        tokio::task::spawn_blocking(move || begin_refresh(&cache, scope))
            .await
            .map_err(|_| OfflineReadError::Cache(CacheError::Unavailable))?
    } else {
        begin_refresh(&cache, scope)
    }
}

pub(crate) fn begin_refresh(
    cache: &OfflineCache,
    scope: CacheScope,
) -> Result<(Option<CacheReadTicket>, Option<CacheError>), OfflineReadError> {
    match cache.begin(scope) {
        Ok(ticket) => Ok((Some(ticket), None)),
        Err(error @ (CacheError::Inactive | CacheError::Superseded)) => {
            Err(OfflineReadError::Cache(error))
        }
        Err(error) => Ok((None, Some(error))),
    }
}

/// 与网络客户端锁独立的账号缓存句柄。格式化不会泄露账号或材料。
#[derive(Clone)]
pub struct OfflineCache {
    repository: Arc<Mutex<Option<OfflineRepository>>>,
    calendar_refresh_lock: Arc<tokio::sync::Mutex<()>>,
    expected_identity: Arc<str>,
    account_alias: Arc<str>,
    guard: Option<super::SharedAccountGuard>,
}
impl OfflineCache {
    /// 在固定共享身份的短提交边界内打开缓存。
    ///
    /// # Errors
    /// 原持久身份已撤销或存储不可用时返回稳定本地错误。
    pub fn open_shared(
        root: &Path,
        account: &str,
        identity: &str,
        key: CacheKey,
        limits: CacheLimits,
        guard: super::SharedAccountGuard,
    ) -> CacheResult<Self> {
        let permit = guard.acquire().map_err(|_| CacheError::Superseded)?;
        let cache = Self::open(root, account, identity, key, limits)?;
        drop(permit);
        Ok(cache.with_shared_account(guard))
    }
    /// 显式维护也必须在真实持久提交前核对原身份。
    ///
    /// # Errors
    /// 原持久身份已撤销或存储不可用时返回稳定本地错误。
    pub fn clear_or_rebuild_shared(
        root: &Path,
        account: &str,
        identity: &str,
        key: CacheKey,
        limits: CacheLimits,
        guard: super::SharedAccountGuard,
    ) -> CacheResult<(Option<Self>, super::CacheClearReport)> {
        let permit = guard.acquire().map_err(|_| CacheError::Superseded)?;
        let (cache, report) = Self::clear_or_rebuild(root, account, identity, key, limits)?;
        drop(permit);
        Ok((cache.map(|cache| cache.with_shared_account(guard)), report))
    }
    /// 返回绑定固定共享代次的新句柄，原句柄保持原归属。
    #[must_use]
    pub fn with_shared_account(mut self, guard: super::SharedAccountGuard) -> Self {
        self.guard = Some(guard);
        self
    }
    pub(super) fn account_alias(&self) -> &str {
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
        key: CacheKey,
        limits: CacheLimits,
    ) -> CacheResult<Self> {
        if expected_identity.trim().is_empty() || expected_identity.len() > 128 {
            return Err(CacheError::InvalidInput);
        }
        Ok(Self {
            repository: Arc::new(Mutex::new(Some(OfflineRepository::open(
                root, account_id, key, limits,
            )?))),
            calendar_refresh_lock: Arc::default(),
            expected_identity: Arc::from(expected_identity.trim()),
            account_alias: Arc::from(account_id.to_ascii_lowercase()),
            guard: None,
        })
    }
    /// 用户确认后清理或重建当前账号业务副本；不处理认证材料。
    ///
    /// # Errors
    /// 清空前失败返回错误；清空后不可用返回空句柄及维护报告。
    pub fn clear_or_rebuild(
        root: &Path,
        account_id: &str,
        expected_identity: &str,
        key: CacheKey,
        limits: CacheLimits,
    ) -> CacheResult<(Option<Self>, super::CacheClearReport)> {
        if expected_identity.trim().is_empty() || expected_identity.len() > 128 {
            return Err(CacheError::InvalidInput);
        }
        let recovery = OfflineRepository::clear_or_rebuild(root, account_id, key, limits)?;
        Ok((
            recovery.repository.map(|repository| Self {
                repository: Arc::new(Mutex::new(Some(repository))),
                calendar_refresh_lock: Arc::default(),
                expected_identity: Arc::from(expected_identity.trim()),
                account_alias: Arc::from(account_id.to_ascii_lowercase()),
                guard: None,
            }),
            recovery.report,
        ))
    }
    /// 释放当前句柄及其 clone 的本进程仓库，保留数据库与其他进程句柄。
    ///
    /// # Errors
    /// 本地同步锁不可用时返回存储错误。
    pub fn close(&self) -> CacheResult<()> {
        self.repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?
            .take();
        Ok(())
    }
    /// 本地精确范围读取，不校验网络认证也不获取客户端锁。
    ///
    /// # Errors
    /// 账号已关闭、记录损坏或存储不可用时返回错误。
    pub fn read(&self, scope: &CacheScope, now: i64) -> CacheResult<Option<CacheRecord>> {
        self.repository(|repository| repository.read(scope, now))
    }

    /// 单次解密 `ImportedSchedules` 并返回完整的导入周次课表（任一周缺失则返回空）。
    ///
    /// # Errors
    /// 账号已关闭、范围无效或导入记录损坏时返回错误。
    pub fn read_imported_course_hub_schedule(
        &self,
        route: ConnectionMode,
        term: &str,
        now: i64,
    ) -> CacheResult<Vec<(crate::domain::Week, crate::domain::WeeklySchedule)>> {
        let imported_scope = CacheScope {
            route,
            query: CacheQuery::ImportedSchedules,
        };
        imported_scope.validate()?;
        let term_weeks_scope = CacheScope {
            route,
            query: CacheQuery::ScheduleWeeks {
                term: term.to_owned(),
            },
        };
        term_weeks_scope.validate()?;
        let Some(imported) = self.read(&imported_scope, now)? else {
            return Ok(Vec::new());
        };
        let Some(term_weeks_record) =
            crate::cache::project_imported_schedule(&imported, term_weeks_scope, now)?
        else {
            return Ok(Vec::new());
        };
        let CachePayload::Weeks(weeks) = term_weeks_record.payload else {
            return Err(CacheError::Corrupt);
        };
        let mut pairs = Vec::with_capacity(weeks.len());
        for week in weeks {
            let single_week_scope = CacheScope {
                route,
                query: CacheQuery::ScheduleWeek {
                    term: term.to_owned(),
                    week: week.serial_number,
                },
            };
            let Some(single_week_record) =
                crate::cache::project_imported_schedule(&imported, single_week_scope, now)?
            else {
                return Ok(Vec::new());
            };
            let CachePayload::Week(schedule) = single_week_record.payload else {
                return Err(CacheError::Corrupt);
            };
            pairs.push((week, schedule));
        }
        Ok(pairs)
    }
    /// 读取当前上海日期；精确日快照缺失时仅从已覆盖的完整导入投影。
    ///
    /// # Errors
    /// 继承本地仓库的稳定错误，不回退到昨日内容。
    pub fn read_today(&self, route: ConnectionMode) -> CacheResult<Option<CacheRecord>> {
        let query = CacheQuery::ScheduleToday {
            date: crate::time::shanghai_date(std::time::SystemTime::now()),
        };
        let current = self.read(
            &CacheScope {
                route,
                query: query.clone(),
            },
            chrono::Utc::now().timestamp(),
        )?;
        if current.is_some() {
            return Ok(current);
        }
        self.read_imported_schedule(route, query)
    }
    /// 精确读取希冀摘要范围，不获取网络客户端锁。
    ///
    /// # Errors
    /// 账号关闭、记录损坏或存储不可用时返回稳定错误。
    pub fn read_judge(
        &self,
        route: ConnectionMode,
        include_expired: bool,
    ) -> CacheResult<Option<CacheRecord>> {
        self.read(
            &CacheScope {
                route,
                query: CacheQuery::JudgeSummaries { include_expired },
            },
            chrono::Utc::now().timestamp(),
        )
    }
    /// 精确读取课程内的作业详情，不依赖在线会话。
    ///
    /// # Errors
    /// 账号关闭、范围无效、记录损坏或存储不可用时返回稳定错误。
    pub fn read_judge_detail(
        &self,
        route: ConnectionMode,
        course_id: String,
        assignment_id: String,
    ) -> CacheResult<Option<CacheRecord>> {
        self.read(
            &CacheScope {
                route,
                query: CacheQuery::JudgeDetail {
                    course_id,
                    assignment_id,
                },
            },
            chrono::Utc::now().timestamp(),
        )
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
    /// 清理后交付新句柄；当前句柄及其所有clone永久失效。
    ///
    /// # Errors
    /// 清除事务失败时保留原句柄；提交后维护结果独立报告。
    pub fn clear_and_reopen(&self) -> CacheResult<(Self, super::CacheClearReport)> {
        let _permit = self
            .guard
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()
            .map_err(|_| CacheError::Superseded)?;
        let mut slot = self
            .repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?;
        let report = slot
            .as_mut()
            .ok_or(CacheError::Superseded)?
            .clear_for_reopen()?;
        let repository = slot.take().ok_or(CacheError::Unavailable)?;
        Ok((
            Self {
                repository: Arc::new(Mutex::new(Some(repository))),
                calendar_refresh_lock: Arc::default(),
                expected_identity: Arc::clone(&self.expected_identity),
                account_alias: Arc::clone(&self.account_alias),
                guard: self.guard.clone(),
            },
            report,
        ))
    }
    // 只串行化校历网络刷新。缓存读取、清理和关闭直接使用仓库锁。
    pub(super) async fn lock_calendar_refresh(&self) -> tokio::sync::OwnedMutexGuard<()> {
        Arc::clone(&self.calendar_refresh_lock).lock_owned().await
    }
    pub(super) fn check_read_generation(&self) -> CacheResult<()> {
        // 只阻断已确认的退出/代次冲突；其他本地故障由begin报告，不剥夺在线读取。
        match self.repository(OfflineRepository::validate_handle) {
            Err(error @ (CacheError::Inactive | CacheError::Superseded)) => Err(error),
            _ => Ok(()),
        }
    }

    pub(super) async fn check_read_generation_async(&self) -> CacheResult<()> {
        let cache = self.clone();
        if tokio::runtime::Handle::try_current().is_ok() {
            tokio::task::spawn_blocking(move || cache.check_read_generation())
                .await
                .map_err(|_| CacheError::Unavailable)?
        } else {
            self.check_read_generation()
        }
    }

    pub(super) async fn deactivate_async(&self) -> CacheResult<()> {
        let cache = self.clone();
        if tokio::runtime::Handle::try_current().is_ok() {
            tokio::task::spawn_blocking(move || cache.deactivate())
                .await
                .map_err(|_| CacheError::Unavailable)?
        } else {
            self.deactivate()
        }
    }

    pub(super) async fn repository_async<T: Send + 'static>(
        &self,
        operation: impl FnOnce(&mut OfflineRepository) -> CacheResult<T> + Send + 'static,
    ) -> CacheResult<T> {
        let cache = self.clone();
        if tokio::runtime::Handle::try_current().is_ok() {
            tokio::task::spawn_blocking(move || cache.repository(operation))
                .await
                .map_err(|_| CacheError::Unavailable)?
        } else {
            self.repository(operation)
        }
    }

    pub(super) async fn failure_async(&self, ticket: CacheReadTicket, now: i64) {
        let cache = self.clone();
        if tokio::runtime::Handle::try_current().is_ok() {
            let _ = tokio::task::spawn_blocking(move || cache.failure(&ticket, now)).await;
        } else {
            self.failure(&ticket, now);
        }
    }

    pub(super) async fn publish_async(
        &self,
        ticket: CacheReadTicket,
        payload: CachePayload,
        now: i64,
    ) -> CacheResult<()> {
        self.repository_async(move |repository| {
            repository
                .publish(&ticket, payload, now, CacheCompleteness::Complete)
                .map(|_| ())
        })
        .await
    }
    pub(super) fn repository<T>(
        &self,
        operation: impl FnOnce(&mut OfflineRepository) -> CacheResult<T>,
    ) -> CacheResult<T> {
        let _permit = self
            .guard
            .as_ref()
            .map(crate::facade::SharedAccountGuard::acquire)
            .transpose()
            .map_err(|_| CacheError::Superseded)?;
        let mut repository = self
            .repository
            .lock()
            .map_err(|_| CacheError::Unavailable)?;
        operation(repository.as_mut().ok_or(CacheError::Superseded)?)
    }
    pub(super) fn fail_scan(&self, parent: &CacheReadTicket, child: Option<&CacheReadTicket>) {
        let now = chrono::Utc::now().timestamp();
        let _ = self.repository(|repository| {
            if let Some(child) = child {
                let _ = repository.record_failure_guarded(child, parent, now);
            }
            repository.record_failure(parent, now)
        });
    }
    pub(super) fn matches(&self, profile: &UserProfile) -> bool {
        [profile.username.as_deref(), profile.school_id.as_deref()]
            .into_iter()
            .flatten()
            .any(|value| value.trim() == self.expected_identity.as_ref())
    }
    pub(super) fn validate_read(&self, ticket: &CacheReadTicket) -> CacheResult<()> {
        self.repository(|repository| repository.validate_read(ticket))
    }
    pub(super) fn begin(&self, scope: CacheScope) -> CacheResult<CacheReadTicket> {
        self.repository(|repository| repository.begin_read(scope))
    }
    pub(super) fn publish(
        &self,
        ticket: &CacheReadTicket,
        payload: CachePayload,
        now: i64,
    ) -> CacheResult<()> {
        self.repository(|repository| {
            repository
                .publish(ticket, payload, now, CacheCompleteness::Complete)
                .map(|_| ())
        })
    }
    pub(super) fn failure(&self, ticket: &CacheReadTicket, now: i64) {
        let _ = self.repository(|repository| repository.record_failure(ticket, now));
    }

    #[cfg(test)]
    pub(crate) fn decrypt_count(&self) -> usize {
        self.repository(|repository| Ok(repository.decrypt_count()))
            .unwrap_or(0)
    }
}

/// 在线内容与本地保存状态独立，保存失败不伪装成学校查询失败。
#[derive(Debug)]
pub struct OfflineRefresh<T> {
    pub data: T,
    pub resolution: RouteResolution,
    /// 用于业务会话写回的实际在线路线；未接入写回或本轮未在线读取时为空。
    pub online_route: Option<ConnectionMode>,
    pub scope: CacheScope,
    pub fetched_at: i64,
    pub save_error: Option<CacheError>,
}

/// 缓存身份和磁盘错误不混入原学校错误分类，旧 CLI 合同保持不变。
#[derive(Debug)]
pub enum OfflineReadError {
    Read(RoutedError),
    Cache(CacheError),
    IdentityMismatch {
        resolution: RouteResolution,
        cache_error: Option<CacheError>,
    },
}

impl UbaaClient {
    /// 保存希冀聚合摘要；包含过期项与默认筛选使用不同的持久范围。
    ///
    /// # Errors
    /// 原聚合错误、身份不符或已关闭的本机账号会阻止本次替换。
    pub async fn refresh_cached_judge(
        &mut self,
        cache: &OfflineCache,
        include_expired: bool,
    ) -> Result<OfflineRefresh<Vec<crate::domain::JudgeAssignmentSummary>>, OfflineReadError> {
        let mut refresh = self
            .prepare_cached_refresh(
                cache,
                ReadonlyFeature::Judge,
                CacheQuery::JudgeSummaries { include_expired },
            )
            .await?;
        let resolution = refresh.resolution;
        let (resolution, read) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::judge::get_assignments(
                self.runtime_for(resolution.mode),
                include_expired,
            )
            .await
        );
        let data = refresh
            .read_result_async(self.finish_routed(resolution, read))
            .await?;
        refresh
            .finish_shared_async(
                data,
                true,
                |data| CachePayload::JudgeSummaries(data.clone()),
                |payload| match payload {
                    CachePayload::JudgeSummaries(items) => Ok(items),
                    _ => Err(CacheError::Corrupt),
                },
            )
            .await
            .map(|value| value.result)
    }

    /// 保存今日课表；同一次捕获的日期同时用于精确请求和缓存键。
    ///
    /// # Errors
    /// 原读取错误、账号不匹配或本机账号已关闭时返回明确分类。
    pub async fn refresh_cached_today(
        &mut self,
        cache: &OfflineCache,
    ) -> Result<OfflineRefresh<Vec<TodayClass>>, OfflineReadError> {
        let campus_date = crate::time::shanghai_date(std::time::SystemTime::now());
        let mut refresh = self
            .prepare_cached_refresh(
                cache,
                ReadonlyFeature::Schedule,
                CacheQuery::ScheduleToday {
                    date: campus_date.clone(),
                },
            )
            .await?;
        let resolution = refresh.resolution;
        let (resolution, read) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::schedule::get_today_for_date(
                self.runtime_for(resolution.mode),
                &campus_date,
            )
            .await
        );
        let data = refresh
            .read_result_async(self.finish_routed(resolution, read))
            .await?;
        refresh
            .finish_shared_async(
                data,
                true,
                |data| CachePayload::Today(data.clone()),
                |payload| match payload {
                    CachePayload::Today(items) => Ok(items),
                    _ => Err(CacheError::Corrupt),
                },
            )
            .await
            .map(|value| value.result)
    }
}

impl OfflineCache {
    /// 为显式提交保存可供重启核对的线索。
    ///
    /// # Errors
    /// 不可用的账号/仓库、容量和生命周期错误分别返回。
    pub fn begin_write_readback(
        &self,
        operation: WriteReadbackOperation,
        route: ConnectionMode,
        started_at: i64,
    ) -> CacheResult<WriteReadbackTicket> {
        self.repository(|repo| repo.begin_write_readback(operation, route, started_at))
    }
    /// 已得到确定结果时，只移除本轮提示，不更改学校结果。
    ///
    /// # Errors
    /// 旧票据或本地故障保留原提示，不能自动再次提交。
    pub fn finish_write_readback(&self, ticket: &WriteReadbackTicket) -> CacheResult<()> {
        self.repository(|repo| repo.finish_write_readback(ticket))
    }
    /// 仅读取当前本地账号的核对线索，不取得网络客户端锁。
    ///
    /// # Errors
    /// 账号关闭、损坏或不可用返回稳定缓存错误。
    pub fn write_readback_hints(&self) -> CacheResult<Vec<WriteReadbackHint>> {
        self.repository(super::OfflineRepository::write_readback_hints)
    }
    /// 用户核对后移除一条本地提示，不推断业务是否成功。
    ///
    /// # Errors
    /// 标识、生命周期或本地事务失败不能显示已移除。
    pub fn dismiss_write_readback(&self, id: &str) -> CacheResult<()> {
        self.repository(|repo| repo.dismiss_write_readback(id))
    }
}
