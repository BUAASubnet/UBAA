//! 聚合客户端的唯一纯 `Auto` 软路由解析、L1 单飞重认证兜底与操作收尾（全部 `&self`）。

use crate::auth::AuthWorkflow;
use crate::connection::{NetworkState, RouteResolution};
use crate::domain::{ConnectionMode, ReadonlyFeature, RoutePolicy};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::routing::should_fallback_to_webvpn;
use crate::runtime::ClientRuntime;
use crate::session::business_cache::Invalidation;

use super::client::UbaaClient;
use super::types::{CallerPinned, Operation, Routed, RoutedError, RoutedResult};
pub(super) mod domains;

/// 同一个只读表达式：
/// 1. 在解析到的初始路线上执行，若遇 401/认证失效通过 `AuthTree` 执行 L1 单飞重认证并重放 1 次；
/// 2. 仅当非 `DIRECT_ONLY` 且 `Auto` 遇到 0 字节连接失败或明确 69 字节校园网拦截页时，
///    记录域名至纯内存 `DomainRoutes`（`TTL = 900s`）并回退到 `WebVPN` 执行。
macro_rules! read_with_fallback {
    ($client:ident, $resolution:ident, $read:expr) => {
        $crate::facade::routing::read_with_fallback!(
            $client,
            $resolution,
            |result: &crate::error::Result<_>| result.is_ok(),
            $read
        )
    };
    ($client:ident, $resolution:ident, $confirms_success:expr, $read:expr) => {{
        let confirms_success = $confirms_success;
        let mut $resolution = $resolution;
        let initial_resolution = $resolution;
        let fast_connect = $resolution.policy == crate::domain::RoutePolicy::Auto
            && $resolution.mode == crate::domain::ConnectionMode::Direct
            && $resolution.diagnostic.network != crate::connection::NetworkState::Campus;

        let network = $client.network_control();
        let observed_gen = $client.auth_tree.l1_gate($resolution.mode).current_gen();
        let (first_result, mut obs) = $crate::transport::context::with_task_observation(Box::pin(
            network.run_read($resolution.mode, fast_connect, async { $read }),
        ))
        .await;

        let result = if first_result.as_ref().is_err_and(|error| {
            error.code == crate::error::ErrorCode::AuthenticationRequired
                && !error.is_business_authentication()
                && !error.is_ibuaa_native_session_unavailable()
        }) && !$client.is_readonly_fork
            && $client.forked_direct_auth_gen.is_none()
            && $client.guard_latest_session_ownership().is_ok()
            && $client
                .try_l1_reauth_for_read($resolution.mode, observed_gen)
                .await
        {
            let (replayed, replay_obs) = $crate::transport::context::with_task_observation(
                Box::pin(network.run_read($resolution.mode, fast_connect, async { $read })),
            )
            .await;
            obs = replay_obs;
            replayed
        } else {
            first_result
        };

        if $resolution.mode == crate::domain::ConnectionMode::WebVpn {
            $client.observe_webvpn_read_obs(&result, confirms_success(&result), &obs);
        }

        let campus_network_required = result
            .as_ref()
            .is_err_and(|error| error.is_campus_network_required());
        let finish_fallback_error = |mut error: crate::error::UbaaError| {
            if campus_network_required {
                error.retryable = false;
            }
            error
        };

        let (resolution, result) =
            match Box::pin(network.run_read(initial_resolution.mode, false, async {
                $client
                    .prepare_read_fallback_obs(&mut $resolution, &result, &obs)
                    .await
            }))
            .await
            {
                Ok(Some(_)) => {
                    $resolution.mode = crate::domain::ConnectionMode::WebVpn;
                    $resolution.diagnostic.mode = $resolution.mode;
                    $resolution.diagnostic.used_fallback = true;
                    let vpn_gen = $client.auth_tree.l1_gate($resolution.mode).current_gen();
                    let (vpn_first, mut vpn_obs) =
                        $crate::transport::context::with_task_observation(Box::pin(
                            network.run_read($resolution.mode, false, async { $read }),
                        ))
                        .await;
                    let fallback_result = if vpn_first.as_ref().is_err_and(|error| {
                        error.code == crate::error::ErrorCode::AuthenticationRequired
                            && !error.is_business_authentication()
                            && !error.is_ibuaa_native_session_unavailable()
                    }) && !$client.is_readonly_fork
                        && $client.forked_direct_auth_gen.is_none()
                        && $client.guard_latest_session_ownership().is_ok()
                        && $client
                            .try_l1_reauth_for_read($resolution.mode, vpn_gen)
                            .await
                    {
                        let (replayed, replay_obs) =
                            $crate::transport::context::with_task_observation(Box::pin(
                                network.run_read($resolution.mode, false, async { $read }),
                            ))
                            .await;
                        vpn_obs = replay_obs;
                        replayed
                    } else {
                        vpn_first
                    };
                    $client.observe_webvpn_read_obs(
                        &fallback_result,
                        confirms_success(&fallback_result),
                        &vpn_obs,
                    );
                    if fallback_result.is_err() && result.is_ok() {
                        (initial_resolution, result)
                    } else {
                        ($resolution, fallback_result.map_err(finish_fallback_error))
                    }
                }
                Ok(None) => ($resolution, result),
                Err(error) => {
                    if result.is_ok() {
                        (initial_resolution, result)
                    } else {
                        $resolution.mode = crate::domain::ConnectionMode::WebVpn;
                        $resolution.diagnostic.mode = $resolution.mode;
                        $resolution.diagnostic.used_fallback = true;
                        ($resolution, Err(finish_fallback_error(error)))
                    }
                }
            };
        (
            resolution,
            result.map_err(crate::error::UbaaError::for_facade),
        )
    }};
}
pub(super) use read_with_fallback;

pub(super) struct RouteExecution<'a> {
    runtime: &'a mut ClientRuntime,
    auth: &'a mut AuthWorkflow,
}

impl<'a> RouteExecution<'a> {
    pub(super) fn new(runtime: &'a mut ClientRuntime, auth: &'a mut AuthWorkflow) -> Self {
        Self { runtime, auth }
    }

    pub(super) fn guard_session_ownership(&mut self) -> Result<()> {
        let clear = || ();
        let generation = self.runtime.authentication_generation();
        if let Err(error) = self.runtime.ensure_session_revision() {
            if error.is_session_conflict() || error.is_shared_account_conflict() {
                if self.runtime.authentication_generation() == generation {
                    self.runtime.clear_memory();
                    if self.runtime.shared.coordinated_store.is_none() {
                        let _ = self.runtime.sync_empty_session_revision();
                    }
                    clear();
                    self.auth.clear();
                }
            } else if error.code == ErrorCode::AuthenticationRequired {
                self.runtime.clear_feature_state();
            }
            return Err(error);
        }
        Ok(())
    }

    pub(super) fn cleanup_result<T>(&mut self, result: &Result<T>) -> Result<()> {
        if should_clear_invalidated_route(result) {
            self.runtime.clear_with(|| self.auth.clear())?;
            return Ok(());
        }
        if result
            .as_ref()
            .is_err_and(|error| error.code == ErrorCode::InternalError)
            && !self.runtime.has_local_session()
        {
            self.runtime.clear_memory();
            self.auth.clear();
        }
        if result
            .as_ref()
            .is_err_and(UbaaError::is_business_authentication)
        {
            self.runtime.clear_feature_state();
        }
        if let Err(error) = self.runtime.ensure_session_revision()
            && (error.is_session_conflict() || error.is_shared_account_conflict())
        {
            self.runtime.clear_memory();
            self.auth.clear();
            return Err(error);
        }
        Ok(())
    }

    pub(super) fn cleanup_sent_write<T>(&mut self, result: &Result<T>) -> bool {
        if !self.runtime.take_non_idempotent_boundary_crossed() {
            return false;
        }
        if should_clear_invalidated_route(result) {
            let _ = self.runtime.clear_with(|| self.auth.clear());
        } else if result
            .as_ref()
            .is_err_and(UbaaError::is_business_authentication)
        {
            self.runtime.clear_feature_state();
        }
        true
    }
}

impl UbaaClient {
    pub(super) async fn try_l1_reauth_for_read(
        &self,
        mode: ConnectionMode,
        observed_gen: u64,
    ) -> bool {
        let mut rt = self.open_call(mode, false);
        self.auth_tree
            .ensure_l1_reauth(&mut rt, observed_gen)
            .await
            .is_ok()
    }

    pub(super) fn observe_webvpn_read_obs<T>(
        &self,
        result: &Result<T>,
        confirms_success: bool,
        obs: &crate::transport::context::TaskNetworkObservation,
    ) {
        if let Ok(mut guard) = self.domain_routes.lock() {
            if confirms_success {
                guard.confirm_recovered(&obs.reached_domains, obs.failure_domain.as_deref());
                for domain in &obs.reached_domains {
                    if obs.failure_domain.as_deref() != Some(domain.as_str()) {
                        self.routing.record_webvpn_fallback(Some(domain));
                    }
                }
            } else if result
                .as_ref()
                .is_err_and(|error| error.code != ErrorCode::AuthenticationRequired)
                && let Some(domain) = &obs.failure_domain
            {
                guard.forget(domain);
                self.routing.domain_routes().forget(domain);
            }
        }
    }

    pub(super) async fn prepare_read_fallback_obs<T>(
        &self,
        resolution: &mut RouteResolution,
        result: &Result<T>,
        obs: &crate::transport::context::TaskNetworkObservation,
    ) -> Result<Option<String>> {
        let Some(domain) = read_fallback_domain(*resolution, result, obs.failure_domain.as_deref())
        else {
            return Ok(None);
        };
        if resolution.diagnostic.network == NetworkState::Campus {
            let reprobed = self.routing.probe_for_user_refresh().await;
            resolution.diagnostic.network = reprobed;
            if reprobed == NetworkState::Campus
                && result
                    .as_ref()
                    .is_err_and(UbaaError::is_campus_network_required)
            {
                return Ok(None);
            }
        }
        if let Ok(mut guard) = self.domain_routes.lock() {
            guard.require_webvpn(domain.to_owned());
        }
        self.routing.record_webvpn_fallback(Some(domain));
        if !self.webvpn_state.has_local_session() && !self.is_readonly_fork {
            let mut rt = self.open_call(ConnectionMode::WebVpn, false);
            let observed = self.auth_tree.l1_gate(ConnectionMode::WebVpn).current_gen();
            let _ = self.auth_tree.ensure_l1_reauth(&mut rt, observed).await;
        }
        if self.webvpn_state.has_local_session() {
            Ok(Some(domain.to_owned()))
        } else {
            Err(authentication_required())
        }
    }

    /// 供宿主仅用于展示目的（不作为写授权）提前解析指定功能的初始路线。
    pub async fn resolve_route_for_feature(&self, feature: ReadonlyFeature) -> RouteResolution {
        let target = domains::operation_to_target(Operation::Feature(feature));
        let selection = self.routing.select_initial_route(target, false).await;
        self.apply_legacy_domain_routes(Operation::Feature(feature), selection.resolution)
    }

    pub(super) fn log_cgyy_route(resolution: RouteResolution, operation: &str) {
        tracing::debug!(
            target: "ubaa::cgyy",
            feature = "cgyy",
            operation,
            route = ?resolution.mode,
            initial_route = ?resolution.diagnostic.initial_route,
            used_fallback = resolution.diagnostic.used_fallback,
            "Cgyy 操作路线决策"
        );
    }

    pub(super) fn log_cgyy_pinned_route(pinned_route: ConnectionMode, operation: &str) {
        tracing::debug!(
            target: "ubaa::cgyy",
            feature = "cgyy",
            operation,
            route = ?pinned_route,
            "Cgyy 使用显式固定路线"
        );
    }

    pub(super) async fn resolve_recovery_operation(
        &self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        self.check_school_requests().map_err(|error| RoutedError {
            error: error.for_facade(),
            resolution: None,
        })?;
        let ownership = self.guard_latest_session_ownership();
        if let Err(err) = &ownership
            && err.code != ErrorCode::AuthenticationRequired
        {
            return Err(RoutedError {
                error: err.clone().for_facade(),
                resolution: None,
            });
        }
        let target = domains::operation_to_target(operation);
        let selection = self.routing.select_initial_route(target, true).await;
        let resolution = self.apply_legacy_domain_routes(operation, selection.resolution);
        ownership.map_err(|error| routed_error(error, resolution))?;
        Ok(resolution)
    }

    pub(super) async fn resolve_operation(
        &self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        self.check_school_requests().map_err(|error| RoutedError {
            error: error.for_facade(),
            resolution: None,
        })?;
        self.guard_latest_routed()?;
        let target = domains::operation_to_target(operation);
        let selection = self.routing.select_initial_route(target, false).await;
        Ok(self.apply_legacy_domain_routes(operation, selection.resolution))
    }

    pub(super) fn resolve_operation_sync(
        &self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        self.check_school_requests().map_err(|error| RoutedError {
            error: error.for_facade(),
            resolution: None,
        })?;
        self.guard_latest_routed()?;
        let policy = self.default_route_policy();
        let network = if policy == RoutePolicy::Auto
            && !matches!(operation, Operation::Bhpan | Operation::HangzhouCgyy)
        {
            use crate::connection::GatewayProbe as _;
            self.probe.probe(std::time::Duration::from_millis(500))
        } else {
            NetworkState::Unknown
        };
        let mode = match policy {
            RoutePolicy::Direct | RoutePolicy::Auto => ConnectionMode::Direct,
            RoutePolicy::WebVpn => ConnectionMode::WebVpn,
        };
        Ok(self.apply_legacy_domain_routes(
            operation,
            RouteResolution {
                mode,
                policy,
                diagnostic: crate::connection::RouteDiagnostic::new(network, mode),
            },
        ))
    }

    fn apply_legacy_domain_routes(
        &self,
        operation: Operation,
        mut resolution: RouteResolution,
    ) -> RouteResolution {
        if resolution.policy != RoutePolicy::Auto {
            return resolution;
        }
        let direct_only =
            crate::routing::domains::is_direct_only_target(domains::operation_to_target(operation));
        if direct_only {
            resolution.mode = ConnectionMode::Direct;
            resolution.diagnostic.mode = ConnectionMode::Direct;
            return resolution;
        }
        if resolution.diagnostic.network == NetworkState::Campus {
            if let Ok(mut guard) = self.domain_routes.lock() {
                guard.campus();
            }
            return resolution;
        }
        if let Ok(guard) = self.domain_routes.lock()
            && (guard.needs_webvpn(operation) || guard.prefers_webvpn(operation))
        {
            resolution.mode = ConnectionMode::WebVpn;
            resolution.diagnostic.mode = ConnectionMode::WebVpn;
            resolution.diagnostic.used_fallback = true;
        }
        resolution
    }

    pub(super) async fn resolve_write_route(
        &self,
        feature: ReadonlyFeature,
        expected_route: Option<ConnectionMode>,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        self.guard_latest_routed()?;
        let resolution = self.resolve_operation(Operation::Feature(feature)).await?;
        if let Some(expected) = expected_route
            && resolution.mode != expected
        {
            return Err(routed_error(
                invalid_input("当前路线已变化，请重新确认"),
                resolution,
            ));
        }
        Ok(resolution)
    }

    pub(super) fn has_stale_fork(&self) -> bool {
        if let Some((d_auth, w_auth, d_life, w_life)) = self.forked_state_gens
            && (d_auth != self.direct_state.authentication_generation()
                || w_auth != self.webvpn_state.authentication_generation()
                || d_life != self.direct_state.feature_state.lifecycle_generation()
                || w_life != self.webvpn_state.feature_state.lifecycle_generation())
        {
            return true;
        }
        self.forked_direct_auth_gen
            .is_some_and(|auth_gen| auth_gen != self.direct_state.authentication_generation())
    }

    pub(super) fn guard_latest_session_ownership(&self) -> Result<()> {
        if self.has_stale_fork() {
            return Err(authentication_required());
        }
        if self.sessions.is_conflicted() || self.session_conflict_seen.load(Ordering::Acquire) {
            self.session_conflict_seen.store(true, Ordering::Release);
            self.clear_all_memory();
            return Err(crate::session::DualSessionCoordinator::conflict_error());
        }
        let direct_rt = self.open_call(ConnectionMode::Direct, false);
        let webvpn_rt = self.open_call(ConnectionMode::WebVpn, false);
        direct_rt.ensure_readonly_generation()?;
        webvpn_rt.ensure_readonly_generation()?;
        let direct_check = direct_rt.ensure_session_revision();
        let webvpn_check = webvpn_rt.ensure_session_revision();
        if let Err(err) = direct_check.and(webvpn_check) {
            if err.is_session_conflict() || err.is_shared_account_conflict() {
                self.clear_all_memory();
            }
            return Err(err);
        }
        Ok(())
    }

    pub(super) fn guard_latest_routed(&self) -> std::result::Result<(), RoutedError> {
        self.guard_latest_session_ownership()
            .map_err(|error| RoutedError {
                error: error.for_facade(),
                resolution: None,
            })
    }

    pub(super) fn guard_caller_pinned_route(&self, route: ConnectionMode) -> Result<()> {
        self.guard_latest_session_ownership()?;
        if !self.state_for(route).has_local_session() {
            return Err(authentication_required());
        }
        Ok(())
    }

    pub(super) fn finish_routed<T>(
        &self,
        resolution: RouteResolution,
        result: Result<T>,
    ) -> RoutedResult<T> {
        if let Err(error) = self.cleanup_route_result(resolution.mode, &result) {
            return Err(routed_error(error, resolution));
        }
        if let Err(error) = self.guard_latest_session_ownership() {
            return Err(routed_error(error, resolution));
        }
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    pub(super) fn finish_caller_pinned<T>(
        &self,
        pinned_route: ConnectionMode,
        result: Result<T>,
    ) -> Result<CallerPinned<T>> {
        self.cleanup_route_result(pinned_route, &result)?;
        self.guard_latest_session_ownership()?;
        result
            .map(|data| CallerPinned { data, pinned_route })
            .map_err(UbaaError::for_facade)
    }

    /// 写请求返回处理：不再转为 `OutcomeUnknown`，而是原样保留确定业务结果或超时/网络错误。
    pub(super) fn finish_routed_write<T>(
        &self,
        resolution: RouteResolution,
        result: Result<T>,
    ) -> RoutedResult<T> {
        let _ = self.cleanup_route_result(resolution.mode, &result);
        let _ = self.guard_latest_session_ownership();
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    fn cleanup_route_result<T>(&self, route: ConnectionMode, result: &Result<T>) -> Result<()> {
        if self.has_stale_fork() {
            return Err(authentication_required());
        }
        self.invalidate_recovery_on_error(result);
        if should_clear_invalidated_route(result) {
            let mut rt = self.open_call(route, false);
            if let Ok(mut workflow) = self.auth_tree.l1_gate(route).workflow.try_lock() {
                rt.clear_with(|| workflow.clear())?;
            } else {
                rt.clear_with(|| {})?;
            }
        } else if result
            .as_ref()
            .is_err_and(UbaaError::is_business_authentication)
        {
            self.state_for(route).feature_state.clear();
        }
        self.guard_latest_session_ownership()
    }

    pub(super) fn clear_all_memory(&self) {
        if self
            .business_sessions
            .invalidate(Invalidation::RevokeAll)
            .is_err()
        {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
        self.clear_runtime_memory();
    }

    pub(super) fn clear_runtime_memory(&self) {
        self.invalidate_read_recovery_batch();
        self.reset_campus_preference();
        self.bhpan_token.clear();
        self.direct_state.clear_memory();
        self.webvpn_state.clear_memory();
        self.auth_tree.clear_all();
        self.repository.unbind_sqlite();
    }
}

use std::sync::atomic::Ordering;

pub(super) fn read_fallback_domain<'a, T>(
    resolution: RouteResolution,
    result: &Result<T>,
    failure_domain: Option<&'a str>,
) -> Option<&'a str> {
    let Err(error) = result else {
        return None;
    };
    if !should_fallback_to_webvpn(error, false, resolution.policy)
        || resolution.mode != ConnectionMode::Direct
    {
        return None;
    }
    failure_domain.filter(|domain| {
        domains::allowed(domain) && !crate::routing::domains::is_direct_only_domain(domain)
    })
}

fn should_clear_invalidated_route<T>(result: &Result<T>) -> bool {
    result
        .as_ref()
        .is_err_and(UbaaError::is_main_session_invalidated)
}

#[track_caller]
fn authentication_required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "需要认证",
    )
}

#[track_caller]
pub(super) fn invalid_input(message: impl Into<String>) -> UbaaError {
    UbaaError::new(ErrorCode::InvalidInput, ErrorKind::Input, false, message)
}

pub(super) fn routed_error(error: UbaaError, resolution: RouteResolution) -> RoutedError {
    RoutedError {
        error: error.for_facade(),
        resolution: Some(resolution),
    }
}
