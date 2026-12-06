//! 聚合客户端的唯一路线解析、运行时选择与操作收尾。

use crate::auth::AuthWorkflow;
use crate::config::FeatureRouteConfig;
use crate::connection::{RouteResolution, resolve_route, resolve_route_async};
use crate::domain::{ConnectionMode, ReadonlyFeature, RoutePolicy};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::runtime::ClientRuntime;
use crate::session::business_cache::Invalidation;

use super::client::UbaaClient;
use super::types::{CallerPinned, Operation, Routed, RoutedError, RoutedResult};
pub(super) mod domains;

/// 同一个只读表达式最多执行两次，每次使用独立路线运行时。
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
        $client
            .runtime_for($resolution.mode)
            .reset_network_observation();
        let network = $client.network_control();
        let fast_connect = $resolution.policy == crate::domain::RoutePolicy::Auto
            && $resolution.mode == crate::domain::ConnectionMode::Direct
            && $resolution.diagnostic.network == crate::connection::NetworkState::OffCampus;
        let result = network
            .run_read($resolution.mode, fast_connect, Box::pin(async { $read }))
            .await;
        if $resolution.mode == crate::domain::ConnectionMode::WebVpn {
            $client
                .observe_webvpn_read(&result, confirms_success(&result))
                .await;
        }
        let campus_network_required = result
            .as_ref()
            .is_err_and(|error| error.is_campus_network_required());
        let finish_fallback_error = |mut error: crate::error::UbaaError| {
            // 保留 WebVPN 的失败原因，避免宿主把这一轮失败重新送回 Direct。
            if campus_network_required {
                error.retryable = false;
            }
            error
        };
        let (resolution, result) = match network
            .run_read(
                $resolution.mode,
                false,
                Box::pin($client.prepare_read_fallback(&mut $resolution, &result)),
            )
            .await
        {
            Ok(Some(_)) => {
                $resolution.mode = crate::domain::ConnectionMode::WebVpn;
                $resolution.diagnostic.mode = $resolution.mode;
                $resolution.diagnostic.used_fallback = true;
                $client
                    .runtime_for($resolution.mode)
                    .reset_network_observation();
                let fallback_result = network
                    .run_read($resolution.mode, false, Box::pin(async { $read }))
                    .await;
                $client
                    .observe_webvpn_read(&fallback_result, confirms_success(&fallback_result))
                    .await;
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

/// 已选定路线的会话检查与操作收尾，两种 facade 共用此实现。
pub(super) struct RouteExecution<'a> {
    runtime: &'a mut ClientRuntime,
    auth: &'a mut AuthWorkflow,
}

impl<'a> RouteExecution<'a> {
    pub(super) fn new(runtime: &'a mut ClientRuntime, auth: &'a mut AuthWorkflow) -> Self {
        Self { runtime, auth }
    }

    pub(super) fn guard_session_ownership(&mut self) -> Result<()> {
        self.guard_session_ownership_with_shared(true).map(|_| ())
    }

    pub(super) fn guard_session_ownership_with_shared(
        &mut self,
        check_shared: bool,
    ) -> Result<bool> {
        if !self.runtime.has_local_session() && !self.auth.has_pending_login() {
            self.runtime.sync_empty_session_revision()?;
            return Ok(false);
        }
        let checked = if check_shared {
            self.runtime.ensure_session_revision()
        } else {
            self.runtime
                .ensure_session_revision_skipping_shared_account()
        };
        if let Err(error) = checked {
            if self.runtime.ensure_primary_client().is_ok() {
                self.runtime.clear_memory();
                self.auth.clear();
            }
            return Err(error);
        }
        Ok(check_shared)
    }

    pub(super) fn cleanup_result<T>(&mut self, result: &Result<T>) -> Result<()> {
        if should_clear_invalidated_route(result) {
            if self.runtime.has_local_session() {
                self.runtime.clear_with(|| self.auth.clear())?;
            } else {
                self.runtime.clear_memory();
                self.auth.clear();
            }
        }
        if result
            .as_ref()
            .is_err_and(|error| error.code == ErrorCode::InternalError)
            && !self.runtime.has_local_session()
        {
            self.runtime.clear_memory();
            self.auth.clear();
        }
        Ok(())
    }

    /// 发送后的清理不能覆盖学校写入结果，未发送的操作交回普通收尾。
    pub(super) fn cleanup_sent_write<T>(&mut self, result: &Result<T>) -> bool {
        if !self.runtime.take_non_idempotent_boundary_crossed() {
            return false;
        }
        let _ = self.cleanup_result(result);
        true
    }
}

impl UbaaClient {
    pub(super) async fn observe_webvpn_read<T>(&self, result: &Result<T>, confirms_success: bool) {
        let pending = {
            let mut domains = self
                .domain_routes
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if result.is_ok() && confirms_success {
                domains.confirm_recovered(
                    &self.webvpn_runtime.reached_domains,
                    self.webvpn_runtime.network_failure_domain.as_deref(),
                    self.route_now(),
                );
            } else if result.as_ref().is_err_and(|error| {
                error.retryable
                    && matches!(error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
            }) && let Some(domain) = &self.webvpn_runtime.network_failure_domain
            {
                domains.forget(domain);
            }
            domains.prepare_save()
        };
        if let Some(save) = pending {
            let _ = tokio::task::spawn_blocking(move || save.commit()).await;
        }
    }
    pub(super) async fn prepare_read_fallback<T>(
        &mut self,
        resolution: &mut RouteResolution,
        result: &Result<T>,
    ) -> Result<Option<String>> {
        let Some(domain) = read_fallback_domain(
            *resolution,
            result,
            self.direct_runtime.network_failure_domain.as_deref(),
        )
        .map(str::to_owned) else {
            return Ok(None);
        };
        if resolution.diagnostic.network == crate::connection::NetworkState::Campus {
            self.probe.invalidate();
            let probe = self.probe.clone();
            let current = tokio::task::spawn_blocking(move || {
                crate::connection::GatewayProbe::probe(
                    probe.as_ref(),
                    std::time::Duration::from_millis(500),
                )
            })
            .await
            .unwrap_or(crate::connection::NetworkState::Unknown);
            resolution.diagnostic.network = current;
            if current == crate::connection::NetworkState::Campus {
                return Ok(None);
            }
        }
        self.domain_routes
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .require_webvpn(domain.clone());
        self.guard_latest_session_ownership()?;
        if !self.webvpn_runtime.has_local_session() {
            return Err(authentication_required());
        }
        let expected = match self.direct_runtime.account_name() {
            Some(value) => value.to_owned(),
            None => self
                .auth_status_route(ConnectionMode::Direct)
                .await?
                .user
                .school_id
                .ok_or_else(|| authentication_required())?,
        };
        let actual = self.auth_status_route(ConnectionMode::WebVpn).await?;
        if actual.user.school_id.as_deref() != Some(expected.as_str()) {
            return Err(UbaaError::new(
                ErrorCode::PermissionDenied,
                ErrorKind::Authentication,
                false,
                "两条路线的账号不一致，请重新登录",
            ));
        }
        Ok(Some(domain))
    }

    fn route_now(&self) -> i64 {
        self.direct_runtime
            .now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |duration| {
                i64::try_from(duration.as_secs()).unwrap_or(i64::MAX)
            })
    }
    /// 为 typed 读取/写入准备解析本次实际路线，不发起业务请求。
    ///
    /// # Errors
    ///
    /// 会话所有权已失效或解析出的路线尚未认证时返回错误。
    #[cfg(any(test, feature = "test-contract"))]
    pub fn resolve_route_for_feature(
        &mut self,
        feature: ReadonlyFeature,
    ) -> Result<RouteResolution> {
        self.resolve_operation_sync(Operation::Feature(feature))
            .map_err(|error| error.error)
    }

    pub(super) fn log_cgyy_route(&mut self, resolution: RouteResolution, operation: &str) {
        let runtime_mode = self.runtime_for(resolution.mode).mode();
        tracing::debug!(
            target: "ubaa::cgyy",
            feature = "cgyy",
            operation,
            route_policy = ?resolution.policy,
            resolved_route = ?resolution.mode,
            selected_runtime = ?runtime_mode,
            "Cgyy 门面完成路线解析"
        );
    }

    pub(super) fn log_cgyy_pinned_route(&mut self, pinned_route: ConnectionMode, operation: &str) {
        let runtime_mode = self.runtime_for(pinned_route).mode();
        tracing::debug!(
            target: "ubaa::cgyy",
            feature = "cgyy",
            operation,
            route_source = "caller_pinned",
            ?pinned_route,
            selected_runtime = ?runtime_mode,
            "Cgyy 门面使用调用方固定路线"
        );
    }

    pub(super) async fn resolve_recovery_operation(
        &mut self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        let resolved = self.resolve_operation(operation).await;
        let resolution = match &resolved {
            Ok(value) => *value,
            Err(error) if error.error.code == ErrorCode::AuthenticationRequired => {
                let Some(value) = error.resolution else {
                    return resolved;
                };
                value
            }
            Err(_) => return resolved,
        };
        if resolution.policy == RoutePolicy::Auto
            && resolution.diagnostic.network != crate::connection::NetworkState::Campus
            && self
                .domain_routes
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .needs_webvpn(operation)
        {
            let mut selected = resolution;
            selected.mode = ConnectionMode::WebVpn;
            selected.diagnostic.mode = ConnectionMode::WebVpn;
            selected.diagnostic.used_fallback = true;
            if !self.route_is_ready(ConnectionMode::WebVpn) {
                return Err(routed_error(authentication_required(), selected));
            }
            return Ok(selected);
        }
        resolved
    }

    fn prepare_resolve_operation_policy(
        &mut self,
        operation: Operation,
    ) -> std::result::Result<(RoutePolicy, FeatureRouteConfig), RoutedError> {
        self.guard_latest_session_ownership()
            .map_err(|error| RoutedError {
                error,
                resolution: None,
            })?;
        Ok(match operation {
            Operation::Authentication
            | Operation::ConnectionRecovery
            | Operation::User
            | Operation::CloudPrint
            | Operation::Bhpan => (self.config.default, FeatureRouteConfig::SAFE_DEFAULT),
            Operation::Feature(feature) => (
                self.config.feature(feature),
                FeatureRouteConfig::for_feature(feature),
            ),
        })
    }

    pub(super) async fn resolve_operation(
        &mut self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        let (policy, row) = self.prepare_resolve_operation_policy(operation)?;
        self.check_school_requests_async()
            .await
            .map_err(|error| RoutedError {
                error,
                resolution: None,
            })?;
        let resolution = resolve_route_async(policy, row, &self.probe).await;
        let (result, pending) = self.finish_resolve_operation(operation, policy, resolution);
        if let Some(save) = pending {
            let _ = tokio::task::spawn_blocking(move || save.commit()).await;
        }
        result
    }

    pub(super) fn resolve_bhpan_scope_sync(
        &mut self,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        let (policy, _) = self.prepare_resolve_operation_policy(Operation::Bhpan)?;
        self.check_school_requests().map_err(|error| RoutedError {
            error,
            resolution: None,
        })?;
        // 云盘在 Auto 和 Direct 下均只走直连，不依赖网关探测。
        if policy == RoutePolicy::WebVpn {
            let resolution = RouteResolution {
                mode: ConnectionMode::WebVpn,
                policy,
                diagnostic: crate::connection::RouteDiagnostic::new(
                    crate::connection::NetworkState::Unknown,
                    ConnectionMode::WebVpn,
                ),
            };
            return Err(routed_error(
                crate::features::bhpan::auth::unavailable(),
                resolution,
            ));
        }
        let resolution = RouteResolution {
            mode: ConnectionMode::Direct,
            policy,
            diagnostic: crate::connection::RouteDiagnostic::new(
                crate::connection::NetworkState::Unknown,
                ConnectionMode::Direct,
            ),
        };
        if !self.route_is_ready(ConnectionMode::Direct) {
            return Err(routed_error(authentication_required(), resolution));
        }
        Ok(resolution)
    }

    pub(super) fn resolve_operation_sync(
        &mut self,
        operation: Operation,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        let (policy, row) = self.prepare_resolve_operation_policy(operation)?;
        self.check_school_requests().map_err(|error| RoutedError {
            error,
            resolution: None,
        })?;
        let resolution = resolve_route(policy, row, self.probe.as_ref());
        let (result, pending) = self.finish_resolve_operation(operation, policy, resolution);
        if let Some(save) = pending {
            save.commit();
        }
        result
    }

    fn finish_resolve_operation(
        &mut self,
        operation: Operation,
        policy: RoutePolicy,
        mut resolution: RouteResolution,
    ) -> (
        std::result::Result<RouteResolution, RoutedError>,
        Option<domains::PendingDomainSave>,
    ) {
        let mut pending = None;
        if policy == RoutePolicy::Auto {
            let mut domains = self
                .domain_routes
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if resolution.diagnostic.network == crate::connection::NetworkState::Campus {
                domains.campus();
                pending = domains.prepare_save();
            } else if resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
                && domains::off_campus_requires_webvpn(operation)
            {
                resolution.mode = ConnectionMode::WebVpn;
                resolution.diagnostic = crate::connection::RouteDiagnostic::new(
                    resolution.diagnostic.network,
                    ConnectionMode::WebVpn,
                );
            } else if domains.prefers_webvpn(operation, self.route_now())
                || (resolution.diagnostic.network != crate::connection::NetworkState::Campus
                    && domains.needs_webvpn(operation))
            {
                resolution.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.used_fallback = true;
            }
        }
        if matches!(operation, Operation::ConnectionRecovery)
            && policy == RoutePolicy::Auto
            && resolution.diagnostic.network == crate::connection::NetworkState::OffCampus
        {
            resolution.mode = ConnectionMode::WebVpn;
            resolution.diagnostic.mode = ConnectionMode::WebVpn;
        }
        let initial_route = resolution.mode;
        let direct_only = matches!(
            operation,
            Operation::Bhpan | Operation::Feature(ReadonlyFeature::Library)
        );
        if initial_route == ConnectionMode::Direct
            && !self.route_is_ready(initial_route)
            && policy == RoutePolicy::Auto
            && resolution.diagnostic.network != crate::connection::NetworkState::Campus
            && !direct_only
        {
            let alternate = alternate_route(initial_route);
            if self.route_is_ready(alternate) {
                resolution.mode = alternate;
                resolution.diagnostic.mode = alternate;
                resolution.diagnostic.used_fallback = true;
            }
        }
        if direct_only && resolution.mode != ConnectionMode::Direct {
            let error = if matches!(operation, Operation::Bhpan) {
                crate::features::bhpan::auth::unavailable()
            } else {
                UbaaError::library_webvpn_unsupported()
            };
            return (Err(routed_error(error, resolution)), pending);
        }
        if !self.route_is_ready(resolution.mode) {
            return (
                Err(routed_error(authentication_required(), resolution)),
                pending,
            );
        }
        (Ok(resolution), pending)
    }

    /// 写入的确认路线与运行时选择共享同一次解析，不能在校验后再次探测。
    pub(super) async fn resolve_write_route(
        &mut self,
        feature: ReadonlyFeature,
        expected_route: Option<ConnectionMode>,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        let resolution = self.resolve_operation(Operation::Feature(feature)).await?;
        if expected_route.is_some_and(|expected| expected != resolution.mode) {
            return Err(routed_error(
                invalid_input("写入路线已变化，请重新确认"),
                resolution,
            ));
        }
        Ok(resolution)
    }

    pub(super) fn guard_latest_session_ownership(&mut self) -> Result<()> {
        self.clear_on_session_conflict()?;
        // 过期读组由读取池重新派生，不能通过清理运行时推进其他读组的父路线代次。
        self.direct_runtime.ensure_readonly_generation()?;
        self.webvpn_runtime.ensure_readonly_generation()?;
        let primary = self.direct_runtime.ensure_primary_client().is_ok();
        let same_shared_scope = matches!(
            (
                &self.direct_runtime.shared_account,
                &self.webvpn_runtime.shared_account
            ),
            (Some(direct), Some(webvpn)) if direct.same_scope(webvpn)
        );
        let mut shared_checked = false;
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let check_shared = !(shared_checked && same_shared_scope);
            let (runtime, auth) = self.route_parts_for(route);
            match RouteExecution::new(runtime, auth)
                .guard_session_ownership_with_shared(check_shared)
            {
                Ok(verified) => {
                    shared_checked |= verified;
                }
                Err(error) => {
                    self.invalidate_read_recovery_batch();
                    if self.clear_on_session_conflict().is_ok() && primary {
                        if error.is_shared_account_conflict() {
                            self.clear_runtime_memory();
                        } else {
                            self.clear_all_memory();
                        }
                    }
                    return Err(error);
                }
            }
        }
        Ok(())
    }

    pub(super) fn guard_latest_routed(&mut self) -> std::result::Result<(), RoutedError> {
        self.guard_latest_session_ownership()
            .map_err(|error| RoutedError {
                error,
                resolution: None,
            })
    }

    pub(super) fn guard_caller_pinned_route(&mut self, route: ConnectionMode) -> Result<()> {
        self.guard_latest_session_ownership()?;
        self.runtime_for(route).check_school_requests()?;
        if !self.route_is_ready(route) {
            return Err(authentication_required());
        }
        Ok(())
    }

    pub(super) fn runtime_for(&mut self, route: ConnectionMode) -> &mut ClientRuntime {
        self.route_parts_for(route).0
    }

    pub(super) fn route_parts_for(
        &mut self,
        route: ConnectionMode,
    ) -> (&mut ClientRuntime, &mut AuthWorkflow) {
        match route {
            ConnectionMode::Direct => (&mut self.direct_runtime, &mut self.direct_auth),
            ConnectionMode::WebVpn => (&mut self.webvpn_runtime, &mut self.webvpn_auth),
        }
    }

    fn route_is_ready(&mut self, route: ConnectionMode) -> bool {
        self.runtime_for(route).has_local_session()
    }

    pub(super) fn finish_routed<T>(
        &mut self,
        resolution: RouteResolution,
        result: Result<T>,
    ) -> RoutedResult<T> {
        if let Err(error) = self.cleanup_route_result(resolution.mode, &result) {
            return Err(routed_error(error, resolution));
        }
        if let Err(error) = self.clear_on_session_conflict() {
            return Err(routed_error(error, resolution));
        }
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    pub(super) fn finish_caller_pinned<T>(
        &mut self,
        pinned_route: ConnectionMode,
        result: Result<T>,
    ) -> Result<CallerPinned<T>> {
        self.cleanup_route_result(pinned_route, &result)?;
        self.clear_on_session_conflict()?;
        result
            .map(|data| CallerPinned { data, pinned_route })
            .map_err(UbaaError::for_facade)
    }

    /// 写请求跨越发送边界后，收尾检查只清理失效状态，不得覆盖确定或未知结果。
    pub(super) fn finish_routed_write<T>(
        &mut self,
        resolution: RouteResolution,
        result: Result<T>,
    ) -> RoutedResult<T> {
        let (runtime, auth) = self.route_parts_for(resolution.mode);
        let result = runtime.finish_non_idempotent_result(result);
        if !RouteExecution::new(runtime, auth).cleanup_sent_write(&result) {
            return self.finish_routed(resolution, result);
        }
        self.invalidate_recovery_on_error(&result);
        let _ = self.guard_latest_session_ownership();
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    fn cleanup_route_result<T>(&mut self, route: ConnectionMode, result: &Result<T>) -> Result<()> {
        self.invalidate_recovery_on_error(result);
        let (runtime, auth) = self.route_parts_for(route);
        let cleanup = RouteExecution::new(runtime, auth).cleanup_result(result);
        self.invalidate_recovery_on_error(&cleanup);
        cleanup
    }

    pub(super) fn clear_all_memory(&mut self) {
        if self
            .business_sessions
            .invalidate(Invalidation::RevokeAll)
            .is_err()
        {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
        self.clear_runtime_memory();
    }

    pub(super) fn clear_runtime_memory(&mut self) {
        self.invalidate_read_recovery_batch();
        if self.direct_runtime.ensure_primary_client().is_ok() {
            self.reset_campus_preference();
        }
        *self.bhpan = super::bhpan::state::BhpanState::default();
        self.bhpan_token.clear();
        self.cloud_print = None;
        self.clear_interactive_context();
        self.direct_runtime.clear_memory();
        self.webvpn_runtime.clear_memory();
        self.direct_auth.clear();
        self.webvpn_auth.clear();
    }
}

pub(super) fn read_fallback_domain<'a, T>(
    resolution: RouteResolution,
    result: &Result<T>,
    failure_domain: Option<&'a str>,
) -> Option<&'a str> {
    if resolution.policy != RoutePolicy::Auto
        || resolution.mode != ConnectionMode::Direct
        || result.as_ref().is_err_and(|error| {
            error.is_network_changed()
                || (!error.retryable && !error.is_campus_network_required())
                || !matches!(error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
        })
    {
        return None;
    }
    failure_domain.filter(|domain| domains::allowed(domain))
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

const fn alternate_route(route: ConnectionMode) -> ConnectionMode {
    match route {
        ConnectionMode::Direct => ConnectionMode::WebVpn,
        ConnectionMode::WebVpn => ConnectionMode::Direct,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(feature = "test-contract")]
    mod business_revocation;

    #[test]
    fn explicit_invalidation_clears_but_timeout_and_server_errors_preserve_session() {
        let valid: Result<()> = Ok(());
        let authentication = UbaaError::authentication_required("需要认证");
        let unspecified: Result<()> = Err(authentication.clone());
        let invalid: Result<()> = Err(authentication.clone().with_main_session_invalidated());
        let business: Result<()> = Err(authentication.with_business_authentication());
        let timeout: Result<()> = Err(UbaaError::new(
            ErrorCode::Timeout,
            ErrorKind::Network,
            true,
            "请求超时",
        ));
        let server_error: Result<()> = Err(UbaaError::new(
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "上游服务暂时不可用",
        ));

        assert!(!should_clear_invalidated_route(&valid));
        assert!(should_clear_invalidated_route(&invalid));
        assert!(!should_clear_invalidated_route(&business));
        assert!(!should_clear_invalidated_route(&unspecified));
        assert!(!should_clear_invalidated_route(&timeout));
        assert!(!should_clear_invalidated_route(&server_error));
    }
}
