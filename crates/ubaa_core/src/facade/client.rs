//! `UbaaClient` 全 `&self` 并发门面入口。

use std::path::{Path, PathBuf};
use std::sync::{
    Arc, RwLock,
    atomic::{AtomicBool, AtomicU64, Ordering},
};
#[cfg(feature = "test-contract")]
use std::time::Duration;
use std::time::SystemTime;

use zeroize::Zeroizing;

use crate::auth::ibuaa::IbuaaCoordinator;
use crate::auth::tree::AuthTree;
use crate::cache::{
    CacheCompleteness, CacheObservation, CachePayload, CacheQuery, CacheResult, CacheScope,
    CachedSemesterSchedule, OfflineRepository, ReadFence,
};
use crate::config::RouteConfig;
use crate::connection::{CachingGatewayProbe, GatewayProbe, NetworkState, SystemGatewayProbe};
use crate::domain::{ConnectionMode, EvaluationCoursesResponse, RoutePolicy, SpocAssignments};
use crate::error::{InitializationFailure, Result};
use crate::events::{CoreEventBus, CoreEventReceiver};
use crate::ports::{HttpTransport, ReqwestTransport};
use crate::repository::{BootstrapSnapshot, Repository};
use crate::routing::RoutingEngine;
use crate::runtime::ClientRuntime;
use crate::runtime::session_state::RouteSessionState;
use crate::session::{DualSessionCoordinator, FileSessionStore};
use crate::transport::{RequestContext, TransportHub};

use super::offline::OfflineCache;
use super::types::RoutedResult;

#[path = "client/account_scope.rs"]
mod account_scope;
#[cfg(all(test, feature = "test-contract"))]
mod account_scope_tests;

#[path = "client/ibuaa.rs"]
mod ibuaa;
#[cfg(test)]
#[path = "client/shared_rebind_tests.rs"]
mod shared_rebind_tests;

#[cfg(test)]
#[path = "client/paging_tests.rs"]
mod paging_tests;

#[path = "client/spoc_classroom_export.rs"]
mod spoc_classroom_export;

/// 聚合客户端，向宿主提供全部 `&self` 并发安全、纯 `Auto` 软路由的业务入口。
pub struct UbaaClient {
    pub(super) raw_diagnostics: super::RawDiagnostics,
    pub(super) events: Arc<CoreEventBus>,
    pub(super) transport_hub: Arc<TransportHub>,
    pub(super) routing: Arc<RoutingEngine>,
    pub(super) auth_tree: Arc<AuthTree>,
    pub(super) repository: Arc<Repository>,
    pub(super) network: super::ClientNetworkControl,
    pub(super) read_recovery_batch: super::required_recovery::ReadRecoveryBatch,
    pub(super) config_dir: Option<PathBuf>,
    pub(super) route_generation: Arc<AtomicU64>,
    pub(super) direct_state: Arc<RouteSessionState>,
    pub(super) webvpn_state: Arc<RouteSessionState>,
    pub(super) sessions: DualSessionCoordinator,
    pub(super) session_conflict_seen: Arc<AtomicBool>,
    pub(super) business_sessions: Arc<crate::session::business_cache::BusinessSessionCache>,
    pub(super) interactive: Arc<super::interactive_auth::state::InteractiveAuthController>,
    pub(super) bhpan: Arc<std::sync::Mutex<super::bhpan::state::BhpanState>>,
    pub(super) bhpan_token: super::bhpan::state::SharedBhpanToken,
    pub(super) cloud_print: Arc<std::sync::Mutex<Option<Box<ClientRuntime>>>>,
    pub(super) cloud_print_login: Arc<tokio::sync::Mutex<()>>,
    pub(super) verified_login: RwLock<Option<(String, uuid::Uuid, bool, std::time::Instant)>>,
    pub(super) verified_login_generations: RwLock<Option<(uuid::Uuid, uuid::Uuid)>>,
    pub(super) consumer_closed: Arc<AtomicBool>,
    pub(super) is_readonly_fork: bool,
    pub(super) forked_direct_auth_gen: Option<uuid::Uuid>,
}

impl UbaaClient {
    /// 判断持久化双路线存储中是否至少存在一个有效会话快照。
    #[must_use]
    pub fn has_saved_session(&self) -> bool {
        self.sessions.has_saved_session()
    }

    #[cfg(all(test, feature = "test-contract"))]
    pub(crate) fn business_cache_for_test(
        &self,
    ) -> &Arc<crate::session::business_cache::BusinessSessionCache> {
        &self.business_sessions
    }

    /// 返回当前客户端的安全请求诊断收集器。
    #[must_use]
    pub fn raw_diagnostics(&self) -> super::RawDiagnostics {
        self.raw_diagnostics.clone()
    }

    /// 返回不持有业务锁的网络观察入口。
    #[must_use]
    pub fn network_control(&self) -> super::ClientNetworkControl {
        self.network.clone()
    }

    /// 返回当前正在等待宿主回填密码的 L0b 请求编号列表，供事件流迟到挂载时补发。
    #[must_use]
    pub fn pending_l0b_requests(&self) -> Vec<u64> {
        self.auth_tree.pending_l0b_request_ids()
    }

    /// 若客户端在事件流挂载前已进入 L0 冷却，返回触发原因供迟到订阅补发 `AuthNeedsInteraction`。
    #[must_use]
    pub fn l0_cooldown_reason(&self) -> Option<String> {
        self.auth_tree.l0_cooldown_reason()
    }

    /// 允许 GUI 在订阅前进入 L0b，稍后从挂起请求恢复投递。
    pub fn enable_interactive_l0b(&self) {
        self.auth_tree.enable_interactive_l0b();
    }

    /// 订阅 Core 单向事件流（`RequestL0bCredential` / `AuthNeedsInteraction` / `ResourceUpdated` / `SessionChanged`）。
    #[must_use]
    pub fn subscribe_events(&self) -> CoreEventReceiver {
        self.events.subscribe()
    }

    /// 宿主响应 `CoreEvent::RequestL0bCredential` 回填密码；密码在 SSO POST 后立刻清零，不落盘。
    #[must_use]
    pub fn supply_l0b_credential(&self, request_id: u64, password: Zeroizing<String>) -> bool {
        self.auth_tree.supply_l0b_credential(request_id, password)
    }

    /// 宿主拒绝或无法提供 L0b 凭据时调用，立即释放 L0 锁并广播 `AuthNeedsInteraction`。
    #[must_use]
    pub fn decline_l0b_credential(&self, request_id: u64) -> bool {
        self.auth_tree.decline_l0b_credential(request_id)
    }

    /// 换网通知：仅调用 `reset_connections()` 失效旧池并后台 500ms 探针更新 `RouteHint`，
    /// 绝不取消健康的在途请求。
    pub fn on_network_changed(&self) {
        self.transport_hub.reset_connections();
        self.auth_tree.clear_transient_l0_cooldown();
        self.routing.probe_in_background();
    }

    /// 撤销依赖原路由的准备结果，重置路由状态并立即重新探测校园网关。
    pub async fn reset_network_routing(&self) -> NetworkState {
        self.route_generation.fetch_add(1, Ordering::AcqRel);
        self.transport_hub.reset_connections();
        self.auth_tree.clear_transient_l0_cooldown();
        self.routing.reset().await
    }

    /// 返回只关闭当前客户端的独立控制句柄。
    #[must_use]
    pub fn close_control(&self) -> super::ClientCloseControl {
        super::ClientCloseControl::new_with_shared(
            Arc::clone(&self.consumer_closed),
            Arc::clone(&self.consumer_closed),
        )
    }

    /// 返回当前客户端绑定的本机共享账号守卫。
    #[must_use]
    pub fn shared_account_guard(&self) -> Option<super::SharedAccountGuard> {
        self.repository
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }

    /// 将当前客户端绑定到宿主管理的本机共享账号代次（`&self`）。
    pub fn bind_shared_account(&self, guard: Option<super::SharedAccountGuard>) {
        self.bind_shared_account_with_diagnostics(guard, None);
    }

    /// 同时传入诊断所需的账号名。首次绑定时可保留该账号已核验的原生会话（`&self`）。
    pub fn bind_shared_account_with_diagnostics(
        &self,
        guard: Option<super::SharedAccountGuard>,
        username: Option<String>,
    ) {
        if self.is_readonly_fork {
            return;
        }
        let current = self.shared_account_guard();
        let guard = guard.map(|guard| {
            if username.is_none() && guard.account_identity().is_some() {
                return guard;
            }
            let identity = username.as_deref().or_else(|| {
                current
                    .as_ref()
                    .filter(|current| current.same_scope(&guard))?
                    .account_identity()
            });
            guard.with_account_identity(identity)
        });
        let changed = match (&current, &guard) {
            (Some(current), Some(next)) => !current.same_account(next),
            _ => true,
        };
        if changed {
            self.reset_campus_preference();
            self.invalidate_read_recovery_batch();
            let adopting_account = username
                .as_deref()
                .filter(|_| current.is_none() && guard.is_some());
            if current.is_some() {
                self.repository.unbind_sqlite();
                self.direct_state.clear_memory();
                self.webvpn_state.clear_memory();
                self.auth_tree.clear_all();
            } else {
                self.repository.clear_memory();
                self.direct_state.reset_msa();
                self.webvpn_state.reset_msa();
            }
            self.auth_tree.ibuaa.reset_scope(adopting_account);
            self.bhpan_token.clear();
            *self
                .bhpan
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) =
                super::bhpan::state::BhpanState::default();
            *self
                .verified_login
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            *self
                .verified_login_generations
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            *self
                .cloud_print
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        }
        if !changed
            && let (Some(previous), Some(next)) = (&current, &guard)
            && previous.retains_session()
            && !next.retains_session()
            && let Err(error) = next
                .with_current(|| {
                    self.clear_business_session_cache();
                    self.auth_tree.ibuaa.discard_ticket_binding()
                })
                .and_then(std::convert::identity)
        {
            tracing::warn!(code = ?error.code, "无法撤销本机持久会话材料");
        }
        let diagnostic_username = guard
            .as_ref()
            .and_then(super::SharedAccountGuard::account_identity)
            .map(str::to_owned);
        self.raw_diagnostics
            .bind_shared_account(guard.clone(), diagnostic_username);
        *self
            .repository
            .shared_account
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = guard;
        if let Some(name) = username {
            self.remember_account_username(&name);
        }
    }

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

    /// 在线读取成功后按读前栅栏提交到统一仓储，未绑定仓储或已被失效超越时静默忽略。
    pub(super) fn persist_read_cache(
        &self,
        fence: Option<&ReadFence>,
        route: ConnectionMode,
        query: CacheQuery,
        payload: CachePayload,
        completeness: CacheCompleteness,
    ) {
        self.persist_read_cache_with_failures(
            fence,
            route,
            query,
            payload,
            completeness,
            Vec::new(),
        );
    }

    pub(super) fn persist_read_cache_with_failures(
        &self,
        fence: Option<&ReadFence>,
        route: ConnectionMode,
        query: CacheQuery,
        payload: CachePayload,
        completeness: CacheCompleteness,
        failed_subscopes: Vec<crate::cache::SubscopeFailure>,
    ) {
        let Some(fence) = fence else {
            return;
        };
        let now_secs = chrono::Utc::now().timestamp();
        let mode = match completeness {
            CacheCompleteness::Complete => crate::cache::CacheWriteMode::ReplaceComplete,
            CacheCompleteness::Partial if failed_subscopes.is_empty() => {
                crate::cache::CacheWriteMode::PreservePreviousIfIncomplete
            }
            CacheCompleteness::Partial => {
                crate::cache::CacheWriteMode::MergeSubscopes(failed_subscopes)
            }
        };
        let _ = self.repository.publish_or_commit(
            fence,
            &CacheScope { route, query },
            payload,
            CacheObservation {
                source_at: now_secs,
                attempted_at: now_secs,
            },
            mode,
        );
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

    /// 启动自驱 SPOC 扫描并节流推送 `CoreEvent::ResourceUpdated`。
    ///
    /// # Errors
    /// 路线解析、认证或 SPOC 扫描失败时返回安全路由错误。
    pub async fn scan_spoc(&self, term_override: Option<&str>) -> RoutedResult<SpocAssignments> {
        let target = super::types::Operation::Feature(crate::domain::ReadonlyFeature::Spoc);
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
                .map(|res| res.data)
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
    ) -> RoutedResult<super::JudgeScanOutcome> {
        let target = super::types::Operation::Feature(crate::domain::ReadonlyFeature::Judge);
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
        let target = super::types::Operation::Feature(crate::domain::ReadonlyFeature::Evaluation);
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
        let target = super::types::Operation::Feature(crate::domain::ReadonlyFeature::Schedule);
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

    /// 使用纯 `Auto` 软路由与配置目录构造客户端；绝不读取或保存 `domain_routes.json`。
    ///
    /// # Errors
    /// 配置目录不可用或双路线会话损坏时返回稳定初始化失败原因。
    pub fn open(config_dir: impl AsRef<Path>) -> Result<Self> {
        Self::open_with_route_pin(config_dir, None)
    }

    /// 供 `core_live` / `bhpan_publish` 显式固定路线打开客户端；App 宿主应使用 [`Self::open`]。
    ///
    /// # Errors
    /// 配置目录不可用或双路线会话损坏时返回稳定初始化失败原因。
    pub fn open_with_route_pin(
        config_dir: impl AsRef<Path>,
        route_pin: Option<ConnectionMode>,
    ) -> Result<Self> {
        Self::open_with_diagnostics(
            config_dir.as_ref(),
            super::RawDiagnostics::default(),
            route_pin,
        )
    }

    fn open_with_diagnostics(
        config_dir: &Path,
        diagnostics: super::RawDiagnostics,
        route_pin: Option<ConnectionMode>,
    ) -> Result<Self> {
        let mut config = RouteConfig::load(config_dir).map_err(|error| {
            error.with_initialization_failure(InitializationFailure::Configuration)
        })?;
        // 生产宿主恒使用纯 Auto 软路由（显式 pin 例外仅由 open_with_route_pin 持有）。
        config.replace_default_policy(match route_pin {
            None => RoutePolicy::Auto,
            Some(ConnectionMode::Direct) => RoutePolicy::Direct,
            Some(ConnectionMode::WebVpn) => RoutePolicy::WebVpn,
        });
        #[cfg(feature = "ux-sim")]
        if let Some(sim) = crate::ports::loopback_sim::config_for(config_dir) {
            let direct =
                crate::ports::loopback_sim::LoopbackSimTransport::new(&sim.base_url, "direct")?;
            let webvpn =
                crate::ports::loopback_sim::LoopbackSimTransport::new(&sim.base_url, "webvpn")?;
            let ibuaa: Arc<dyn HttpTransport> = Arc::new(
                crate::ports::loopback_sim::LoopbackSimTransport::new(&sim.base_url, "ibuaa")?,
            );
            let probe = CachingGatewayProbe::new(
                Box::new(crate::ports::loopback_sim::SimGatewayProbe::new(
                    sim.config_dir,
                )) as Box<dyn GatewayProbe>,
                std::time::Duration::ZERO,
            );
            return Self::build_with_all_transports(
                direct,
                webvpn,
                ibuaa,
                FileSessionStore::new(config_dir).map_err(|error| {
                    error.with_initialization_failure(InitializationFailure::Session)
                })?,
                config,
                probe,
                (diagnostics, route_pin, Some(config_dir.to_path_buf())),
            )
            .map_err(|error| error.with_initialization_failure(InitializationFailure::Session));
        }
        let probe = CachingGatewayProbe::with_default_ttl(
            Box::new(SystemGatewayProbe) as Box<dyn GatewayProbe>
        );
        let client = Self::build_with_probe(
            ReqwestTransport::new(),
            ReqwestTransport::new(),
            FileSessionStore::new(config_dir).map_err(|error| {
                error.with_initialization_failure(InitializationFailure::Session)
            })?,
            config,
            probe,
            (diagnostics, route_pin, Some(config_dir.to_path_buf())),
        )
        .map_err(|error| error.with_initialization_failure(InitializationFailure::Session))?;
        Ok(client)
    }

    /// 使用可注入传输和文件会话存储构造客户端，默认采用 `Auto` 策略和系统网关探测。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(feature = "test-contract")]
    #[doc(hidden)]
    pub fn with_transports<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: FileSessionStore,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            RouteConfig::default(),
            CachingGatewayProbe::with_default_ttl(
                Box::new(SystemGatewayProbe) as Box<dyn GatewayProbe>
            ),
            (super::RawDiagnostics::default(), None, None),
        )
    }

    /// 使用可注入传输和路由输入构造聚合客户端。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(feature = "test-contract")]
    #[doc(hidden)]
    pub fn with_routing<TDirect, TWebVpn, P>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: FileSessionStore,
        config: RouteConfig,
        probe: P,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
        P: GatewayProbe + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            config,
            CachingGatewayProbe::with_default_ttl(Box::new(probe) as Box<dyn GatewayProbe>),
            (super::RawDiagnostics::default(), None, None),
        )
    }

    /// 使用可注入传输、路由输入与探测缓存 TTL 构造测试客户端。
    ///
    /// # Errors
    /// 双路线会话协调器或任一路线运行时无法初始化时返回错误。
    #[cfg(feature = "test-contract")]
    #[doc(hidden)]
    pub fn with_routing_and_probe_ttl<TDirect, TWebVpn, P>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: FileSessionStore,
        config: RouteConfig,
        probe: P,
        probe_ttl: Duration,
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
        P: GatewayProbe + 'static,
    {
        Self::build_with_probe(
            direct_transport,
            webvpn_transport,
            store,
            config,
            CachingGatewayProbe::new(Box::new(probe) as Box<dyn GatewayProbe>, probe_ttl),
            (super::RawDiagnostics::default(), None, None),
        )
    }

    pub(crate) fn build_with_probe<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        store: FileSessionStore,
        config: RouteConfig,
        probe: CachingGatewayProbe<Box<dyn GatewayProbe>>,
        extras: (
            super::RawDiagnostics,
            Option<ConnectionMode>,
            Option<PathBuf>,
        ),
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        Self::build_with_all_transports(
            direct_transport,
            webvpn_transport,
            Arc::new(ReqwestTransport::new()),
            store,
            config,
            probe,
            extras,
        )
    }

    fn build_with_all_transports<TDirect, TWebVpn>(
        direct_transport: TDirect,
        webvpn_transport: TWebVpn,
        ibuaa_http: Arc<dyn HttpTransport>,
        store: FileSessionStore,
        config: RouteConfig,
        probe: CachingGatewayProbe<Box<dyn GatewayProbe>>,
        extras: (
            super::RawDiagnostics,
            Option<ConnectionMode>,
            Option<PathBuf>,
        ),
    ) -> Result<Self>
    where
        TDirect: HttpTransport + 'static,
        TWebVpn: HttpTransport + 'static,
    {
        let (diagnostics, route_pin, config_dir) = extras;
        let business_sessions = Arc::new(
            crate::session::business_cache::BusinessSessionCache::new(&store),
        );
        let sessions = DualSessionCoordinator::new(store)?.with_business_cache(&business_sessions);
        let probe = Arc::new(probe);
        let events = Arc::new(CoreEventBus::new());
        let direct_http: Arc<dyn HttpTransport> =
            Arc::new(crate::ports::diagnostics::RecordingTransport {
                inner: direct_transport,
                diagnostics: diagnostics.clone(),
                route: ConnectionMode::Direct,
            });
        let webvpn_http: Arc<dyn HttpTransport> =
            Arc::new(crate::ports::diagnostics::RecordingTransport {
                inner: webvpn_transport,
                diagnostics: diagnostics.clone(),
                route: ConnectionMode::WebVpn,
            });
        let transport_hub = Arc::new(TransportHub::from_transports(
            direct_http,
            webvpn_http,
            ibuaa_http,
        ));
        let ibuaa = Arc::new(match config_dir.as_deref() {
            Some(dir) => IbuaaCoordinator::new(Arc::clone(transport_hub.ibuaa_http()), dir),
            None => IbuaaCoordinator::disabled(),
        });
        let auth_tree = Arc::new(AuthTree::new(Arc::clone(&events), Arc::clone(&ibuaa)));
        let repository = Repository::new(Arc::clone(&events));

        #[cfg(feature = "test-contract")]
        let routing = Arc::new(RoutingEngine::for_test(
            Arc::clone(&probe),
            route_pin,
            Some(config),
        ));
        #[cfg(not(feature = "test-contract"))]
        let _ = config;
        #[cfg(not(feature = "test-contract"))]
        let routing = Arc::new(RoutingEngine::production_with_probe(
            Arc::clone(&probe),
            route_pin,
        ));

        let shared_closed = Arc::new(AtomicBool::new(false));
        let mut direct_state = build_route_state(
            ConnectionMode::Direct,
            &sessions,
            &transport_hub,
            &diagnostics,
            &shared_closed,
            &business_sessions,
        )?;
        let mut webvpn_state = build_route_state(
            ConnectionMode::WebVpn,
            &sessions,
            &transport_hub,
            &diagnostics,
            &shared_closed,
            &business_sessions,
        )?;

        direct_state.shared_account = Arc::clone(&repository.shared_account);
        webvpn_state.shared_account = Arc::clone(&repository.shared_account);

        let network = super::ClientNetworkControl::new(probe.clone());
        let hub_for_change = Arc::clone(&transport_hub);
        network.on_network_change(Arc::new(move || {
            hub_for_change.reset_connections();
        }));
        let (direct_state, webvpn_state) = RouteSessionState::pair(direct_state, webvpn_state);
        Ok(Self {
            raw_diagnostics: diagnostics,
            events,
            transport_hub,
            routing,
            auth_tree,
            repository: Arc::new(repository),
            network,
            read_recovery_batch: super::required_recovery::ReadRecoveryBatch::default(),
            config_dir,
            route_generation: Arc::new(AtomicU64::new(0)),
            direct_state,
            webvpn_state,
            sessions,
            session_conflict_seen: Arc::new(AtomicBool::new(false)),
            business_sessions,
            interactive: Arc::new(
                super::interactive_auth::state::InteractiveAuthController::default(),
            ),
            bhpan: Arc::new(std::sync::Mutex::new(
                super::bhpan::state::BhpanState::default(),
            )),
            bhpan_token: super::bhpan::state::SharedBhpanToken::default(),
            cloud_print: Arc::default(),
            cloud_print_login: Arc::default(),
            verified_login: RwLock::new(None),
            verified_login_generations: RwLock::new(None),
            consumer_closed: shared_closed,
            is_readonly_fork: false,
            forked_direct_auth_gen: None,
        })
    }

    /// 打开一个栈上请求执行视图（零锁，供任意 `&self` 并发调用使用）。
    #[must_use]
    pub(crate) fn open_call(&self, route: ConnectionMode, use_fast_connect: bool) -> ClientRuntime {
        let state = Arc::clone(self.state_for(route));
        let ctx = RequestContext::for_read(use_fast_connect);
        if self.is_readonly_fork {
            ClientRuntime::from_route_state_readonly(state, ctx)
        } else {
            ClientRuntime::from_route_state(state, ctx)
        }
    }

    #[must_use]
    pub(crate) fn state_for(&self, route: ConnectionMode) -> &Arc<RouteSessionState> {
        match route {
            ConnectionMode::Direct => &self.direct_state,
            ConnectionMode::WebVpn => &self.webvpn_state,
        }
    }

    #[must_use]
    pub(crate) fn runtime_for(&self, route: ConnectionMode) -> ClientRuntime {
        self.open_call(route, false)
    }

    /// 返回当前存在活动会话的路线列表。
    #[must_use]
    pub fn active_routes(&self) -> Vec<ConnectionMode> {
        let mut active = Vec::new();
        if self.direct_state.has_local_session() {
            active.push(ConnectionMode::Direct);
        }
        if self.webvpn_state.has_local_session() {
            active.push(ConnectionMode::WebVpn);
        }
        active
    }

    /// 返回当前客户端使用的默认路由策略（生产恒为 `RoutePolicy::Auto`，除非显式固定路线）。
    #[must_use]
    pub fn default_route_policy(&self) -> RoutePolicy {
        self.routing.default_policy()
    }
}

fn build_route_state(
    mode: ConnectionMode,
    sessions: &DualSessionCoordinator,
    transport_hub: &Arc<TransportHub>,
    diagnostics: &super::RawDiagnostics,
    shared_closed: &Arc<AtomicBool>,
    business_sessions: &Arc<crate::session::business_cache::BusinessSessionCache>,
) -> Result<RouteSessionState> {
    let store = sessions.route_store(mode);
    let persisted = crate::session::SessionStore::load_versioned(&store)?;
    let mut state = RouteSessionState::from_versioned(
        mode,
        Arc::clone(transport_hub),
        Arc::new(store.clone()),
        Some(store),
        persisted,
        Arc::new(SystemTime::now),
    )?;
    state.diagnostics = diagnostics.clone();
    *state
        .consumer_closed
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner) = Arc::clone(shared_closed);
    *state
        .business_sessions
        .write()
        .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(Arc::clone(business_sessions));
    Ok(state)
}
