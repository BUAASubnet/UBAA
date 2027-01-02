//! 聚合客户端的唯一纯 `Auto` 软路由解析、L1 单飞重认证兜底与操作收尾（全部 `&self`）。

use crate::auth::tree::ReauthOutcome;
use crate::connection::{NetworkState, RouteResolution};
use crate::domain::{ConnectionMode, ReadonlyFeature};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::routing::should_fallback_to_webvpn;
use crate::runtime::ClientRuntime;
use crate::session::business_cache::Invalidation;

use super::client::UbaaClient;
use super::types::{CallerPinned, Operation, Routed, RoutedError, RoutedResult};
use crate::routing::domains::{is_allowed_domain, is_direct_only_domain};

/// 同一个只读表达式：
/// 1. 在解析到的初始路线上执行，若遇 401/认证失效通过 `AuthTree` 执行 L1 单飞重认证并重放 1 次；
/// 2. 仅当非 `DIRECT_ONLY` 且 `Auto` 遇到 0 字节连接失败或明确 69 字节校园网拦截页时，
///    回退到 `WebVPN` 执行，业务读取确认成功后才记录域名偏好。
macro_rules! read_with_fallback {
    ($client:ident, $resolution:ident, $read:expr) => {
        $crate::facade::routing::read_with_fallback!(
            $client,
            $resolution,
            |result: &crate::error::Result<_>| result.is_ok(),
            $read
        )
    };
    ($client:ident, $resolution:ident, $confirms_success:expr, $read:expr) => {
        $crate::facade::routing::read_with_fallback!(
            $client,
            $resolution,
            $confirms_success,
            true,
            $read
        )
    };
    ($client:ident, $resolution:ident, $confirms_success:expr, $allow_fallback:expr, $read:expr) => {{
        let confirms_success = $confirms_success;
        let selection = $resolution;
        let mut $resolution = selection.resolution;
        let initial_resolution = $resolution;
        let mut auth_recovered = false;
        let allow_fallback = $allow_fallback && selection.allow_webvpn_fallback;
        let fast_connect = allow_fallback && selection.use_fast_connect;

        let network = $client.network_control();
        let (result, obs) = Box::pin($client.read_with_reauth(
            $resolution.mode,
            fast_connect,
            &mut auth_recovered,
            || async { $read },
        ))
        .await;

        if $resolution.mode == crate::domain::ConnectionMode::WebVpn {
            $client.observe_webvpn_read_obs(
                selection.target,
                None,
                &result,
                confirms_success(&result),
                &obs,
            );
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

        let (mut resolution, result) = if !allow_fallback {
            ($resolution, result)
        } else {
            match Box::pin(network.run_read(initial_resolution.mode, false, async {
                $client
                    .prepare_read_fallback_obs(&mut $resolution, &result, &obs)
                    .await
            }))
            .await
            {
                Ok(Some(fallback_domain)) => {
                    let (fallback_result, vpn_obs) = Box::pin($client.read_with_reauth(
                        $resolution.mode,
                        false,
                        &mut auth_recovered,
                        || async { $read },
                    ))
                    .await;
                    $client.observe_webvpn_read_obs(
                        selection.target,
                        Some(fallback_domain.as_str()),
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
                        ($resolution, Err(finish_fallback_error(error)))
                    }
                }
            }
        };
        resolution.auth_recovered |= auth_recovered;
        (
            resolution,
            result.map_err(crate::error::UbaaError::for_facade),
        )
    }};
}
pub(super) use read_with_fallback;
mod route_owner;

impl UbaaClient {
    /// 首选路线和回退路线各自最多重放一次，重认证失败时优先保留重认证的故障域名。
    pub(super) async fn read_with_reauth<T, F: Future<Output = Result<T>>>(
        &self,
        mode: ConnectionMode,
        fast_connect: bool,
        auth_recovered: &mut bool,
        read: impl Fn() -> F,
    ) -> (Result<T>, crate::transport::context::TaskNetworkObservation) {
        let network = self.network_control();
        let attempt = || {
            Box::pin(crate::transport::context::with_task_observation(Box::pin(
                network.run_read(
                    mode,
                    fast_connect,
                    Box::pin(self.read_on_verified_route(mode, Box::pin(read()))),
                ),
            )))
        };
        let observed_gen = self.auth_tree.l1_gate(mode).current_gen();
        let state = self.state_for(mode);
        let generation = state.authentication_generation();
        let (first, obs) = attempt().await;
        let first_error = match first {
            Err(error) if error.permits_primary_reauth() => error,
            // 同一轮 401 的首个请求清除主会话时，其余读取可能先收到代次撤销通知。
            Err(error) if error.is_replaced_session() && state.expired(generation) => error,
            result => return (result, obs),
        };
        if let Err(error) = self.guard_latest_session_ownership() {
            return (Err(error), obs);
        }
        let (reauth, reauth_obs) =
            crate::transport::context::with_task_observation(network.run_read(
                mode,
                fast_connect,
                Box::pin(self.try_l1_reauth_for_read(mode, observed_gen)),
            ))
            .await;
        match reauth {
            Ok(_) if first_error.is_replaced_session() && !state.expired(generation) => {
                (Err(first_error), obs)
            }
            Ok(outcome) => {
                *auth_recovered |= matches!(outcome, ReauthOutcome::Refreshed { .. });
                attempt().await
            }
            // 后台依赖重认证的具体拒绝原因决定跳过本轮或暂停登录。
            Err(error)
                if state.runtime_mode == super::RuntimeMode::BackgroundIsolated
                    && (error.is_captcha_required()
                        || error.auth_diagnostic().is_some_and(|d| d.reason.is_some())) =>
            {
                (Err(error), reauth_obs)
            }
            Err(error) if error.permits_primary_reauth() => {
                (Err(first_error.with_primary_reauth_exhausted()), obs)
            }
            Err(error) if reauth_obs.failure_domain.is_some() => (Err(error), reauth_obs),
            Err(error) => (Err(error), obs),
        }
    }

    pub(super) async fn try_l1_reauth_for_read(
        &self,
        mode: ConnectionMode,
        observed_gen: u64,
    ) -> Result<ReauthOutcome> {
        let mut rt = self.open_call(mode, false);
        self.auth_tree.ensure_l1_reauth(&mut rt, observed_gen).await
    }

    pub(super) fn observe_webvpn_read_obs<T>(
        &self,
        target: Operation,
        fallback_domain: Option<&str>,
        result: &Result<T>,
        confirms_success: bool,
        obs: &crate::transport::context::TaskNetworkObservation,
    ) {
        let failed = result
            .as_ref()
            .is_err_and(|error| error.code != ErrorCode::AuthenticationRequired);
        if !confirms_success && failed {
            self.routing.forget_target(target);
        }
        self.routing
            .observe_webvpn_recovery(fallback_domain, confirms_success, failed, obs);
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
        self.prepare_webvpn_fallback(resolution, Some(domain))
            .await?;
        Ok(Some(domain.to_owned()))
    }

    pub(super) async fn prepare_webvpn_fallback(
        &self,
        resolution: &mut RouteResolution,
        domain: Option<&str>,
    ) -> Result<()> {
        resolution.switch_to_webvpn();
        self.guard_latest_session_ownership()?;
        let mode = ConnectionMode::WebVpn;
        let observed = self.auth_tree.l1_gate(mode).current_gen();
        if self.webvpn_state.has_local_session() {
            match Box::pin(self.ensure_route_owner(mode)).await {
                Ok(()) => return Ok(()),
                Err(error) if !error.permits_primary_reauth() => return Err(error),
                Err(_) => {}
            }
        }
        let recovery = self.try_l1_reauth_for_read(mode, observed).await;
        resolution.auth_recovered |= matches!(recovery, Ok(ReauthOutcome::Refreshed { .. }));
        self.guard_latest_session_ownership()?;
        let verified = if self.webvpn_state.has_local_session() {
            Box::pin(self.ensure_route_owner(mode)).await
        } else {
            Err(match recovery {
                Err(error) if error.permits_primary_reauth() => {
                    error.with_primary_reauth_exhausted()
                }
                Err(error) => error,
                Ok(_) => authentication_required(),
            })
        };
        if let Err(error) = verified {
            if let Some(domain) = domain {
                self.routing.record_webvpn_recovery_needed(domain);
            }
            return Err(error);
        }
        Ok(())
    }

    /// 供宿主仅用于展示目的（不作为写授权）提前解析指定功能的初始路线。
    pub async fn resolve_route_for_feature(&self, feature: ReadonlyFeature) -> RouteResolution {
        self.routing
            .select_initial_route(Operation::Feature(feature), false)
            .await
            .resolution
    }

    pub(super) fn log_cgyy_route(selection: crate::routing::RouteSelection, operation: &str) {
        let resolution = selection.resolution;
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
        let selection = self.routing.select_initial_route(operation, true).await;
        let resolution = selection.resolution;
        ownership.map_err(|error| routed_error(error, resolution))?;
        Ok(resolution)
    }

    pub(super) async fn resolve_operation(
        &self,
        operation: Operation,
    ) -> std::result::Result<crate::routing::RouteSelection, RoutedError> {
        self.check_school_requests().map_err(|error| RoutedError {
            error: error.for_facade(),
            resolution: None,
        })?;
        self.guard_latest_routed()?;
        let selection = self.routing.select_initial_route(operation, false).await;
        Ok(selection)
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
        Ok(self.routing.select_initial_route_sync(operation))
    }

    pub(super) async fn resolve_write_route(
        &self,
        feature: ReadonlyFeature,
        expected_route: Option<ConnectionMode>,
    ) -> std::result::Result<RouteResolution, RoutedError> {
        self.guard_latest_routed()?;
        let resolution = self
            .resolve_operation(Operation::Feature(feature))
            .await?
            .resolution;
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

    pub(super) fn guard_latest_session_ownership(&self) -> Result<()> {
        if self.sessions.is_conflicted() || self.session_conflict_seen.load(Ordering::Acquire) {
            self.session_conflict_seen.store(true, Ordering::Release);
            self.clear_all_memory();
            return Err(UbaaError::session_conflict());
        }
        let direct_rt = self.open_call(ConnectionMode::Direct, false);
        let webvpn_rt = self.open_call(ConnectionMode::WebVpn, false);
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

    pub(super) fn guard_logout_session_ownership(&self) -> Result<()> {
        if self.sessions.is_conflicted() || self.session_conflict_seen.load(Ordering::Acquire) {
            self.session_conflict_seen.store(true, Ordering::Release);
            self.clear_all_memory();
            return Err(UbaaError::session_conflict());
        }
        if let Err(err) = self.sessions.check_logout_ownership(
            self.direct_state.current_session_revision(),
            self.webvpn_state.current_session_revision(),
        ) {
            if err.is_session_conflict() || err.is_shared_account_conflict() {
                self.session_conflict_seen.store(true, Ordering::Release);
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
        if result.is_ok() {
            self.persist_business_session(resolution.mode);
        }
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    pub(super) async fn read_on_pinned_route<T>(
        &self,
        route: ConnectionMode,
        read: impl AsyncFnOnce(&mut ClientRuntime) -> Result<T>,
    ) -> Result<CallerPinned<T>> {
        self.guard_caller_pinned_route(route)?;
        Box::pin(self.ensure_route_owner(route)).await?;
        let mut runtime = self.open_call(route, false);
        let session = runtime.session_stamp();
        let mut result = self
            .network
            .run_read(route, false, read(&mut runtime))
            .await;
        if let Err(error) = &mut result {
            error.record_invalid_session(session);
        }
        self.finish_caller_pinned(route, result)
    }

    pub(super) async fn execute_prepared_write<T>(
        &self,
        resolution: RouteResolution,
        write: impl AsyncFnOnce(&mut ClientRuntime) -> Result<T>,
    ) -> RoutedResult<T> {
        self.guard_latest_session_ownership()
            .map_err(|error| routed_error(error, resolution))?;
        let mut runtime = self.open_call(resolution.mode, false);
        Box::pin(self.ensure_route_owner(resolution.mode))
            .await
            .map_err(|error| routed_error(error, resolution))?;
        runtime.begin_non_idempotent_operation();
        let session = runtime.session_stamp();
        let mut result = write(&mut runtime).await;
        if let Err(error) = &mut result {
            error.record_invalid_session(session);
        }
        self.finish_routed_write(resolution, result)
    }

    pub(super) fn finish_caller_pinned<T>(
        &self,
        pinned_route: ConnectionMode,
        result: Result<T>,
    ) -> Result<CallerPinned<T>> {
        self.cleanup_route_result(pinned_route, &result)?;
        self.guard_latest_session_ownership()?;
        if result.is_ok() {
            self.persist_business_session(pinned_route);
        }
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
        if self.guard_latest_session_ownership().is_ok() && result.is_ok() {
            self.persist_business_session(resolution.mode);
        }
        result
            .map(|data| Routed { data, resolution })
            .map_err(|error| routed_error(error, resolution))
    }

    fn cleanup_route_result<T>(&self, route: ConnectionMode, result: &Result<T>) -> Result<()> {
        if let Some(session) = result.as_ref().err().and_then(UbaaError::invalid_session) {
            let mut rt = self.open_call(route, false);
            if let Ok(mut workflow) = self.auth_tree.l1_gate(route).workflow.try_lock() {
                rt.clear_with_session(session, || workflow.clear())?;
            } else {
                rt.clear_with_session(session, || {})?;
            }
        }
        self.guard_latest_session_ownership()
    }

    pub(super) fn clear_all_memory(&self) {
        if self.sessions.invalidate(Invalidation::RevokeAll).is_err() {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
        self.clear_runtime_memory();
    }

    pub(super) fn clear_runtime_memory(&self) {
        self.mail_state().reset();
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
    // SSO 核验失败可触发本次读取回退，业务域名偏好表只记录业务域名。
    failure_domain.filter(|domain| {
        (domain.eq_ignore_ascii_case("sso.buaa.edu.cn") || is_allowed_domain(domain))
            && !is_direct_only_domain(domain)
    })
}

#[track_caller]
pub(super) fn authentication_required() -> UbaaError {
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

#[cfg(all(test, feature = "test-support"))]
#[path = "routing/tests/business_revocation.rs"]
mod business_revocation;

#[cfg(test)]
mod tests {
    use super::*;
    use crate::facade::testing::{
        EncryptedFileSessionStore, FnTransport, HttpRequest, PanicTransport, RouteSessionSnapshot,
        RouteSessions, TestProbe, from_webvpn_url, zero_byte_connect_error,
    };

    #[tokio::test]
    async fn 直连重认证快速建连失败保留单点登录域名并回退网关() {
        let root = ubaa_test_support::test_temp_dir("reauth_fallback").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        };
        store
            .save_routes(&RouteSessions::new(Some(slot.clone()), Some(slot)))
            .unwrap();
        let client = UbaaClient::with_routing(
            FnTransport(|request: HttpRequest| {
                assert!(request.url.starts_with("https://sso.buaa.edu.cn/"));
                assert!(crate::facade::operation_control::fast_connect());
                Err(zero_byte_connect_error("单点登录连接失败"))
            }),
            PanicTransport,
            store,
            None,
            TestProbe::Fixed(NetworkState::Unknown),
        )
        .unwrap();
        let route = client.resolve_operation(Operation::User).await.unwrap();
        let (resolved, result) = read_with_fallback!(client, route, {
            match route.mode {
                ConnectionMode::Direct => Err(authentication_required()),
                ConnectionMode::WebVpn => Ok(route.mode),
            }
        });
        assert_eq!(result.unwrap(), ConnectionMode::WebVpn);
        assert_eq!(resolved.diagnostic.initial_route, ConnectionMode::Direct);
        assert!(resolved.diagnostic.used_fallback);
    }

    #[tokio::test]
    async fn 网关核对账号时连接单点登录失败会清除成绩的全部候选域名() {
        let root = ubaa_test_support::test_temp_dir("owner_route").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        let slot = RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1000,
        };
        store
            .save_routes(&RouteSessions::new(None, Some(slot)))
            .unwrap();
        let client = UbaaClient::with_routing(
            PanicTransport,
            FnTransport(|request: HttpRequest| {
                let url = from_webvpn_url(&request.url).unwrap();
                assert!(url.starts_with("https://sso.buaa.edu.cn/"));
                Err(zero_byte_connect_error("单点登录连接失败"))
            }),
            store,
            None,
            TestProbe::Fixed(NetworkState::Unknown),
        )
        .unwrap();
        client.remember_account_username("fixture-user");
        let target = Operation::Feature(ReadonlyFeature::Grades);
        for domain in crate::routing::domains::domains_for(target) {
            client.routing.record_webvpn_fallback(domain);
        }
        let route = client.resolve_operation(target).await.unwrap();
        let (resolved, result) = read_with_fallback!(client, route, Ok(()));
        assert_eq!(resolved.mode, ConnectionMode::WebVpn);
        assert_eq!(result.unwrap_err().code, ErrorCode::NetworkError);
        assert_eq!(
            client.routing.select_initial_route_sync(target).mode,
            ConnectionMode::Direct
        );
    }
}
