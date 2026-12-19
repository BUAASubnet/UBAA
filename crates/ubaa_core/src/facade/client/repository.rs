//! 客户端离线仓储、读缓存与渐进扫描入口。

use std::path::Path;
use std::sync::Arc;
use std::time::SystemTime;

use crate::cache::{
    CacheObservation, CachePayload, CacheQuery, CacheResult, CacheScope, CacheWriteMode,
    CachedSemesterSchedule, OfflineRepository, ReadFence,
};
use crate::connection::RouteResolution;
use crate::domain::{ConnectionMode, EvaluationCoursesResponse, SpocAssignments};
use crate::repository::BootstrapSnapshot;
use crate::runtime::ClientRuntime;

use super::super::offline::OfflineCache;
use super::super::types::{Operation, Routed, RoutedResult};
use super::super::{JudgeScanOutcome, SpocScanOutcome};
use super::UbaaClient;

impl UbaaClient {
    /// 绑定离线缓存仓库，用于同步 `BootstrapSnapshot`、`mutation_seq` 与自驱扫描器写回。
    ///
    /// # Errors
    /// 保留结果类型以兼容调用方；当前绑定不会失败。
    pub fn bind_offline_cache(&self, cache: &OfflineCache) -> CacheResult<()> {
        if self.is_readonly_fork {
            return Err(crate::cache::CacheError::Superseded);
        }
        if let Some(guard) = &cache.guard {
            self.bind_shared_account_with_diagnostics(
                Some(guard.clone()),
                Some(cache.expected_identity.to_string()),
            );
        }
        cache.attach_to_repository(&self.repository);
        Ok(())
    }

    /// 直接绑定 `OfflineRepository` 到 Core 统一 `Repository`。
    pub fn bind_sqlite_repository(&self, repo: OfflineRepository) {
        if self.is_readonly_fork {
            return;
        }
        let owner = self
            .direct_state
            .account_name()
            .or_else(|| self.webvpn_state.account_name())
            .or_else(|| self.expected_route_owner());
        self.repository.bind_sqlite(repo, owner.map(Arc::from));
    }

    /// 解绑并清除内存仓储（退出/切号时使用）。
    pub fn unbind_repository(&self) {
        if !self.is_readonly_fork {
            self.repository.unbind_sqlite();
        }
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

    pub(in crate::facade) async fn read_for_cache<
        T,
        F: Future<Output = crate::error::Result<T>>,
    >(
        &self,
        resolution: RouteResolution,
        owner: Option<&str>,
        read: impl Fn(ClientRuntime) -> F,
    ) -> RoutedResult<T> {
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            |result: &crate::error::Result<T>| result.is_ok(),
            true,
            owner,
            read(self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    pub(in crate::facade) async fn read_and_cache<
        T,
        F: Future<Output = crate::error::Result<T>>,
    >(
        &self,
        resolution: RouteResolution,
        query: Option<CacheQuery>,
        read: impl Fn(ClientRuntime) -> F,
        project: impl FnOnce(&T) -> (CachePayload, bool),
    ) -> RoutedResult<T> {
        let fence = self.repository.begin_fence().ok().flatten();
        let routed = self.read_for_cache(resolution, None, read).await?;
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
        agenda_db_path: Option<&Path>,
        term_override: Option<&str>,
    ) -> CacheResult<BootstrapSnapshot> {
        let now = crate::time::shanghai_now(SystemTime::now());
        self.repository
            .load_bootstrap_snapshot(agenda_db_path, now, term_override)
    }

    /// 供跨进程轮询或恢复后核对的轻量单调 `control.mutation_seq` 检查。
    ///
    /// # Errors
    /// 未绑定仓储或账号已退出时返回稳定缓存错误。
    pub fn check_mutation_seq(&self) -> CacheResult<u64> {
        self.repository.current_mutation_seq()
    }

    /// 读取当前账号的缓存业务写入序号和日程文件变更指纹。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或读取失败时返回缓存错误。
    pub fn storage_watermark(&self) -> CacheResult<crate::cache::StorageWatermark> {
        self.repository.storage_watermark()
    }

    /// 返回当前已绑定仓储的数值用量（不读取业务正文）。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或存储失败时返回稳定缓存错误。
    pub fn cache_usage(&self) -> CacheResult<crate::cache::CacheUsage> {
        self.repository.with_sqlite(OfflineRepository::usage)
    }

    /// 清理可淘汰业务缓存及纯内存临时缓冲，永久保留 `user_state`。
    ///
    /// # Errors
    /// 未绑定仓储、账号已退出或存储失败时返回稳定缓存错误。
    pub fn clear_cache(&self) -> CacheResult<()> {
        self.repository.clear()
    }

    /// 直接通过 `UbaaClient` 统一仓储按需读取已持久化缓存记录（供宿主/Bridge 无 `OfflineCache` 读回）。
    ///
    /// # Errors
    /// 未绑定仓储、范围无效、账号已退出或记录损坏时返回稳定缓存错误。
    pub fn read_cached_query(
        &self,
        query: crate::cache::CacheQuery,
    ) -> CacheResult<Option<crate::cache::CacheRecord>> {
        let now_secs = chrono::Utc::now().timestamp();
        self.repository.read_cache(
            &crate::cache::CacheScope {
                route: ConnectionMode::Direct,
                query,
            },
            now_secs,
        )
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

    /// 启动 20 周课表导入自驱扫描，导入至不可淘汰 `user_state`。
    ///
    /// # Errors
    /// 路线解析、认证或课表导入失败时返回安全路由错误。
    pub async fn scan_schedule_import(&self, term: &str) -> RoutedResult<CachedSemesterSchedule> {
        let target = Operation::Feature(crate::domain::ReadonlyFeature::Schedule);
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
                crate::repository::scanners::schedule_import::run_schedule_import_scan(
                    &mut rt,
                    &self.auth_tree,
                    &self.repository,
                    fence.as_ref(),
                    term,
                    now_secs,
                )
                .await
            });
        self.finish_routed(resolution, outcome)
    }
}
