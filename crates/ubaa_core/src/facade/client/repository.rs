//! 客户端离线仓储、读缓存与渐进扫描入口。

use std::path::Path;
#[cfg(any(test, feature = "test-support"))]
use std::sync::Arc;
use std::time::SystemTime;

use crate::cache::{
    CacheError, CacheObservation, CachePayload, CacheQuery, CacheRecord, CacheResult, CacheScope,
    CacheWriteMode, CachedSemesterSchedule, OfflineRepository, ReadFence,
};
use crate::domain::{ConnectionMode, EvaluationCoursesResponse, SpocAssignments};
use crate::repository::BootstrapSnapshot;
use crate::routing::RouteSelection;
use crate::runtime::ClientRuntime;

use super::super::offline::OfflineCache;
use super::super::types::{Operation, Routed, RoutedResult};
use super::super::{JudgeScanOutcome, SpocScanOutcome};
use super::UbaaClient;

impl UbaaClient {
    /// 绑定离线缓存仓库，用于同步 `BootstrapSnapshot`、`mutation_seq` 与自驱扫描器写回。
    ///
    /// # Errors
    /// 账号已退出、缓存已关闭或设备标识无法保存。
    pub fn bind_offline_cache(&self, cache: &OfflineCache) -> CacheResult<()> {
        if self.direct_state.runtime_mode == crate::facade::RuntimeMode::BackgroundIsolated {
            return Err(crate::cache::CacheError::Inactive);
        }
        if let Some(guard) = &cache.guard {
            self.bind_account_fence_with_diagnostics(
                Some(guard.clone()),
                Some(cache.expected_identity.to_string()),
            );
        }
        let user = cache.user_db()?;
        let epoch = user.mail_binding_epoch()?;
        self.auth_tree
            .ibuaa
            .bind_user(user, &cache.expected_identity)?;
        let mut mail = self.mail_state();
        cache.attach_to_repository(&self.repository);
        mail.mail_binding_epoch = epoch;
        Ok(())
    }

    /// 直接绑定 `OfflineRepository` 到 Core 统一 `Repository`。
    #[cfg(any(test, feature = "test-support"))]
    pub fn bind_sqlite_repository(&self, repo: OfflineRepository) {
        let owner = self
            .direct_state
            .account_name()
            .or_else(|| self.webvpn_state.account_name())
            .or_else(|| self.expected_route_owner());
        self.repository.bind_sqlite(repo, owner.map(Arc::from));
    }

    /// 解绑并清除内存仓储（退出/切号时使用）。
    pub fn unbind_repository(&self) {
        self.auth_tree.ibuaa.unbind_user();
        self.repository.unbind_sqlite();
    }

    /// 记录当前绑定账号的用户名，供冷启动 L0b 重认证、原生会话校验与业务会话缓存恢复使用。
    pub fn remember_account_username(&self, username: &str) {
        self.auth_tree.remember_username(Some(username));
        for state in [&self.direct_state, &self.webvpn_state] {
            if state.verified_owner_matches(username) == Some(true) {
                state.hydrate_verified_business_sessions();
            }
        }
    }

    /// 读取当前内存认证树记录的账号用户名（供测试与诊断核对）。
    #[must_use]
    pub fn known_account_username(&self) -> Option<String> {
        self.auth_tree.known_username()
    }

    pub(in crate::facade) async fn read_routed<T, F: Future<Output = crate::error::Result<T>>>(
        &self,
        resolution: RouteSelection,
        read: impl Fn(ClientRuntime) -> F,
    ) -> RoutedResult<T> {
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            read(self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    pub(in crate::facade) async fn read_and_cache<
        T,
        F: Future<Output = crate::error::Result<T>>,
    >(
        &self,
        resolution: RouteSelection,
        query: Option<CacheQuery>,
        read: impl Fn(ClientRuntime) -> F,
        project: impl FnOnce(&T) -> (CachePayload, bool),
    ) -> RoutedResult<T> {
        let fence = self.repository.begin_fence().ok().flatten();
        let routed = self.read_routed(resolution, read).await?;
        if let (Some(fence), Some(query)) = (fence.as_ref(), query) {
            let (payload, complete) = project(&routed.data);
            let mode = if complete {
                CacheWriteMode::ReplaceComplete
            } else {
                CacheWriteMode::PreservePreviousIfIncomplete
            };
            let _ =
                self.persist_read_cache(Some(fence), routed.resolution.mode, query, payload, mode);
        }
        Ok(routed)
    }

    pub(in crate::facade) fn persist_read_cache(
        &self,
        fence: Option<&ReadFence>,
        route: ConnectionMode,
        query: CacheQuery,
        payload: CachePayload,
        mode: CacheWriteMode,
    ) -> CacheResult<Option<crate::cache::CachePublication>> {
        let Some(fence) = fence else {
            return Ok(None);
        };
        let now_secs = chrono::Utc::now().timestamp();
        self.repository
            .publish_or_commit(
                fence,
                &CacheScope { route, query },
                payload,
                CacheObservation {
                    source_at: now_secs,
                    attempted_at: now_secs,
                },
                mode,
            )
            .map(|outcome| Some(outcome.publication))
    }

    /// 同步冷启动加载离线基线（今日/本周课表、首页待办、脱敏资料、`mutation_seq`、`account_epoch`）。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或读取损坏时返回稳定缓存错误。
    pub fn load_bootstrap_snapshot(
        &self,
        config_dir: Option<&Path>,
        term_override: Option<&str>,
    ) -> CacheResult<BootstrapSnapshot> {
        let now = crate::time::shanghai_now(SystemTime::now());
        self.repository
            .load_bootstrap_snapshot(config_dir, now, term_override)
    }

    /// 供测试核对缓存写入和失效操作是否推进 `meta.mutation_seq`。
    ///
    /// # Errors
    /// 未绑定仓储或账号已退出时返回稳定缓存错误。
    #[cfg(any(test, feature = "test-support"))]
    pub fn check_mutation_seq(&self) -> CacheResult<u64> {
        self.repository.current_mutation_seq()
    }

    /// 返回当前已绑定仓储的数值用量（不读取业务正文）。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或存储失败时返回稳定缓存错误。
    pub fn cache_usage(&self) -> CacheResult<crate::cache::CacheUsage> {
        self.repository.with_sqlite(OfflineRepository::usage)
    }

    /// 清理可淘汰业务缓存及纯内存临时缓冲，永久保留 `account_values`。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或存储失败时返回稳定缓存错误。
    pub fn clear_cache(&self) -> CacheResult<()> {
        self.mail_state().bodies.clear();
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let state = &self.state_for(mode).feature_state;
            state.meter_catalogs.clear();
            state.repair().clear();
        }
        self.repository.clear()
    }

    /// 按查询范围读取当前账号的持久缓存。
    ///
    /// # Errors
    /// 未绑定仓储、范围无效、账号已退出或记录损坏时返回稳定缓存错误。
    pub fn read_cached_query(
        &self,
        query: crate::cache::CacheQuery,
    ) -> CacheResult<Option<crate::cache::CacheRecord>> {
        let now_secs = chrono::Utc::now().timestamp();
        let scope = crate::cache::CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        if !matches!(
            scope.query,
            CacheQuery::ScheduleTerms
                | CacheQuery::ScheduleWeeks { .. }
                | CacheQuery::ScheduleWeek { .. }
        ) {
            return self.repository.read_cache(&scope, now_secs);
        }
        self.repository.with_sqlite(|repo| {
            let direct = repo.read(&scope, now_secs)?;
            let imported = repo.read_imported_schedule(scope.route, scope.query, now_secs)?;
            Ok(crate::cache::newest_schedule(direct, imported))
        })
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
        let Some(imported) = self.repository.read_cache(&imported_scope, now)? else {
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
        let now = chrono::Utc::now().timestamp();
        self.repository.with_sqlite(|repo| {
            let scope = CacheScope { route, query };
            if let Some(current) = repo.read(&scope, now)? {
                return Ok(Some(current));
            }
            repo.read_imported_schedule(route, scope.query, now)
        })
    }

    /// 按当前校园周读取阳光打卡概览。
    ///
    /// # Errors
    /// 本地仓库不可用或缓存内容损坏时返回缓存错误。
    pub fn read_cached_ygdk(&self) -> CacheResult<Option<CacheRecord>> {
        let now = chrono::Utc::now().timestamp();
        let scope = crate::cache::ygdk::selection_scope(ConnectionMode::Direct, now)?;
        self.repository
            .with_sqlite(|repo| repo.read_in_tx(|batch| batch.read_projected(&scope, now)))
    }

    /// 在同一缓存读事务中读取 SPOC 当前学期指针及作业列表。
    ///
    /// # Errors
    /// 未绑定仓储、账号代次失效或缓存内容损坏时返回本地错误。
    pub fn read_cached_spoc(&self) -> CacheResult<Option<crate::cache::CacheRecord>> {
        self.repository.with_sqlite(|repo| {
            repo.read_in_tx(|batch| {
                batch.read_projected(
                    &CacheScope {
                        route: ConnectionMode::Direct,
                        query: CacheQuery::SpocSelection,
                    },
                    chrono::Utc::now().timestamp(),
                )
            })
        })
    }

    /// 启动自驱 SPOC 扫描并节流推送 `CoreEvent::ResourceUpdated`。
    ///
    /// # Errors
    /// 路线解析、认证或 SPOC 扫描失败时返回安全路由错误。
    pub async fn scan_spoc(&self, term_override: Option<&str>) -> RoutedResult<SpocAssignments> {
        self.scan_spoc_observed(term_override)
            .await
            .map(|routed| Routed {
                data: routed.data.data,
                resolution: routed.resolution,
            })
    }

    /// 扫描 SPOC 并返回本次完整度及持久化当前学期的选择。
    ///
    /// # Errors
    /// 路线解析、认证或扫描失败时返回安全路由错误。
    pub async fn scan_spoc_observed(
        &self,
        term_override: Option<&str>,
    ) -> RoutedResult<SpocScanOutcome> {
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Spoc);
        let fence = self.repository.begin_fence().ok().flatten();
        let resolution = self.resolve_operation(target).await?;
        let now_secs = chrono::Utc::now().timestamp();
        let (resolution, outcome) =
            crate::facade::routing::read_with_fallback!(self, resolution, {
                let mut rt = self.open_call(
                    resolution.mode,
                    resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
                        && resolution.mode == ConnectionMode::Direct,
                );
                crate::repository::scanners::spoc::run_spoc_scan(
                    &mut rt,
                    &self.auth_tree,
                    &self.repository,
                    fence.as_ref(),
                    term_override,
                    now_secs,
                )
                .await
            });
        self.finish_routed(resolution, outcome)
    }

    pub(crate) async fn scan_judge_list_only(&self) -> RoutedResult<JudgeScanOutcome> {
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Judge);
        let resolution = self.resolve_operation(target).await?;
        self.read_routed(resolution, |mut rt| async move {
            crate::repository::scanners::judge::run_judge_list_only(&mut rt, &self.auth_tree).await
        })
        .await
    }

    /// 启动自驱希冀（Judge）扫描（跨课程 L2 串行 + 课内 `buffer_unordered(4)` 无 3xx 自动跳转）。
    ///
    /// # Errors
    /// 路线解析、认证或希冀扫描失败时返回安全路由错误。
    pub async fn scan_judge(
        &self,
        include_expired: bool,
        force_refresh: bool,
    ) -> RoutedResult<JudgeScanOutcome> {
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Judge);
        let fence = self.repository.begin_fence().ok().flatten();
        let resolution = self.resolve_operation(target).await?;
        let now_secs = chrono::Utc::now().timestamp();
        let (resolution, outcome) =
            crate::facade::routing::read_with_fallback!(self, resolution, {
                let mut rt = self.open_call(
                    resolution.mode,
                    resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
                        && resolution.mode == ConnectionMode::Direct,
                );
                crate::repository::scanners::judge::run_judge_scan(
                    &mut rt,
                    &self.auth_tree,
                    &self.repository,
                    fence.as_ref(),
                    crate::repository::scanners::judge::JudgeScanOptions {
                        include_expired,
                        force_refresh,
                    },
                    now_secs,
                )
                .await
            });
        self.finish_routed(resolution, outcome)
    }

    /// 启动自驱教学评教扫描并原子更新缓存。
    ///
    /// # Errors
    /// 路线解析、认证或评教扫描失败时返回安全路由错误。
    pub async fn scan_evaluation(&self) -> RoutedResult<EvaluationCoursesResponse> {
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Evaluation);
        let fence = self.repository.begin_fence().ok().flatten();
        let resolution = self.resolve_operation(target).await?;
        let now_secs = chrono::Utc::now().timestamp();
        let (resolution, outcome) =
            crate::facade::routing::read_with_fallback!(self, resolution, {
                let mut rt = self.open_call(
                    resolution.mode,
                    resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
                        && resolution.mode == ConnectionMode::Direct,
                );
                crate::repository::scanners::evaluation::run_evaluation_scan(
                    &mut rt,
                    &self.auth_tree,
                    &self.repository,
                    fence.as_ref(),
                    now_secs,
                )
                .await
            });
        self.finish_routed(resolution, outcome)
    }

    /// 启动 20 周课表导入自驱扫描，导入至不可淘汰 `account_values`。
    ///
    /// # Errors
    /// 路线解析、认证或课表导入失败时返回安全路由错误。
    pub async fn scan_schedule_import(&self, term: &str) -> RoutedResult<CachedSemesterSchedule> {
        if term.trim().is_empty() {
            return Err(self.academic_input_error("学期不能为空"));
        }
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Schedule);
        let fence = self.repository.begin_fence();
        let resolution = self.resolve_operation(target).await?;
        let fence = fence.map_err(|error| {
            super::super::routing::routed_error(
                crate::repository::scanners::import_error(error),
                resolution.resolution,
            )
        })?;
        let identity = if fence.is_some() {
            Some(
                self.resolve_academic_identity(resolution.resolution.mode)
                    .await?,
            )
        } else {
            None
        };

        let (resolution, outcome) =
            crate::facade::routing::read_with_fallback!(self, resolution, {
                let mut rt = self.open_call(
                    resolution.mode,
                    resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
                        && resolution.mode == ConnectionMode::Direct,
                );
                if let Some(identity) = &identity {
                    self.seed_academic_identity(&rt, identity).await?;
                }
                crate::repository::scanners::schedule_import::run_schedule_import_scan(
                    &mut rt,
                    &self.auth_tree,
                    &self.repository,
                    fence.as_ref(),
                    term,
                )
                .await
            });
        self.finish_routed(resolution, outcome)
    }
}
