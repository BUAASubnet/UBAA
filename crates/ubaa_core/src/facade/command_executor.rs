//! 直接执行写命令中心（`CommandExecutor`）：
//! - 全 `&self` 并发接口，无两阶段 `WriteIntent`/`PendingWrite`/`OutcomeUnknown`；
//! - 写前 401/SSO 单飞重放 1 次；
//! - 仅当未发送 TCP POST 字节且非 `DIRECT_ONLY` 遇 0 字节连接失败或明确 69 字节校园网拦截页时，
//!   在命令级切换至 `WebVPN` 并从头重建整条命令（含重新获取与会话绑定的提交令牌）；
//! - 一旦进入 POST 发送（`reqwest::retry::never()`），永不切换路线也不自动重试，失败直接返回 `Timeout`/`NetworkError`；
//! - 写成功后立即 `repository.invalidate(...)` 推进 `control.mutation_seq`、写入 `scope_watermarks`、
//!   取消在途陈旧 `QuerySingleflight` 并触发静默事件推送。

use futures_util::future::BoxFuture;

use crate::auth::tree::SubsystemKind;
use crate::cache::{CacheInvalidation, CacheQuery};
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, Result};
use crate::events::CoreEvent;
use crate::routing::domains::{RouteTarget, domains_for, is_direct_only_target};
use crate::routing::should_fallback_to_webvpn;
use crate::runtime::ClientRuntime;

use super::client::UbaaClient;
use super::types::{Routed, RoutedError, RoutedResult};

pub(crate) struct WriteCommandSpec<'a> {
    pub(crate) target: RouteTarget,
    pub(crate) subsystem: Option<SubsystemKind>,
    pub(crate) impacts: Vec<CacheInvalidation>,
    pub(crate) extra_queries: Vec<CacheQuery>,
    pub(crate) singleflight_domains: &'a [&'a str],
    pub(crate) resource_name: &'a str,
}

impl UbaaClient {
    /// 命令级统一写执行引擎（`&self`）。
    pub(crate) async fn execute_command_write<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        op: F,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a mut ClientRuntime) -> BoxFuture<'a, Result<T>> + Send + Sync,
    {
        self.execute_command_write_with_client(spec, move |_client, rt| op(rt))
            .await
    }

    /// 命令级统一写执行引擎（`&self`），并在发送前校验当前权威路线仍匹配 `expected_route`。
    pub(crate) async fn execute_command_write_if_route_matches<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        expected_route: ConnectionMode,
        op: F,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a mut ClientRuntime) -> BoxFuture<'a, Result<T>> + Send + Sync,
    {
        self.execute_command_write_inner(spec, Some(expected_route), move |_client, rt| op(rt))
            .await
    }

    /// 命令级统一写执行引擎（`&self`），按可选 `expected_route` 决定是否要求路线匹配。
    pub(crate) async fn execute_command_write_opt_route<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        expected_route: Option<ConnectionMode>,
        op: F,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a mut ClientRuntime) -> BoxFuture<'a, Result<T>> + Send + Sync,
    {
        self.execute_command_write_inner(spec, expected_route, move |_client, rt| op(rt))
            .await
    }

    /// 带 `&UbaaClient` 引用的命令级统一写执行引擎（`&self`）。
    pub(crate) async fn execute_command_write_with_client<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        op: F,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a UbaaClient, &'a mut ClientRuntime) -> BoxFuture<'a, Result<T>>
            + Send
            + Sync,
    {
        self.execute_command_write_inner(spec, None, op).await
    }

    async fn execute_command_write_inner<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        expected_route: Option<ConnectionMode>,
        op: F,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a UbaaClient, &'a mut ClientRuntime) -> BoxFuture<'a, Result<T>>
            + Send
            + Sync,
    {
        if self.is_readonly_fork {
            return Err(RoutedError {
                error: crate::error::UbaaError::invalid_input("只读派生实例不能执行写入操作"),
                resolution: None,
            });
        }
        if let Err(err) = self.guard_latest_session_ownership() {
            return Err(RoutedError {
                error: err.for_facade(),
                resolution: None,
            });
        }

        let _l2_guard = match spec.subsystem {
            Some(kind) => Some(self.auth_tree.subsystem_gate(kind).lock().await),
            None => None,
        };

        let direct_only = is_direct_only_target(spec.target);
        let selection = self.routing.select_initial_route(spec.target, false).await;
        let mut resolution = selection.resolution;
        if let Some(expected) = expected_route
            && resolution.mode != expected
        {
            return Err(super::routing::routed_error(
                super::routing::invalid_input("当前路线已变化，请重新确认"),
                resolution,
            ));
        }

        let (first_res, first_sent) = self.run_write_once_with_reauth(resolution.mode, &op).await;

        let final_res = match first_res {
            Ok(value) => Ok(value),
            Err(error)
                if expected_route.is_none()
                    && !first_sent
                    && resolution.mode == ConnectionMode::Direct
                    && should_fallback_to_webvpn(&error, direct_only, resolution.policy) =>
            {
                for domain in domains_for(spec.target) {
                    self.routing.record_webvpn_fallback(Some(domain));
                    if let Ok(mut guard) = self.domain_routes.lock() {
                        guard.remember(domain);
                    }
                }
                resolution.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.used_fallback = true;
                let (vpn_res, _vpn_sent) = self
                    .run_write_once_with_reauth(ConnectionMode::WebVpn, &op)
                    .await;
                vpn_res
            }
            Err(error) => Err(error),
        };

        match final_res {
            Ok(value) => {
                if let Ok(mutation_seq) = self.repository.invalidate(
                    resolution.mode,
                    &spec.impacts,
                    &spec.extra_queries,
                    spec.singleflight_domains,
                ) {
                    self.events.emit(CoreEvent::ResourceUpdated {
                        scope_key: None,
                        resource: spec.resource_name.to_owned(),
                        mutation_seq,
                        batch_final: true,
                    });
                }
                let _ = self.guard_latest_session_ownership();
                Ok(Routed {
                    data: value,
                    resolution,
                })
            }
            Err(error) => {
                self.cleanup_write_failure(resolution.mode, &error);
                Err(super::routing::routed_error(error, resolution))
            }
        }
    }

    async fn run_write_once_with_reauth<T, F>(
        &self,
        mode: ConnectionMode,
        op: &F,
    ) -> (Result<T>, bool)
    where
        F: for<'a> Fn(&'a UbaaClient, &'a mut ClientRuntime) -> BoxFuture<'a, Result<T>>
            + Send
            + Sync,
    {
        let observed_gen = self.auth_tree.l1_gate(mode).current_gen();
        let mut rt = self.open_call(mode, false);
        let first = op(self, &mut rt).await;
        let sent = rt.has_sent_write();
        if first.as_ref().is_err_and(|err| {
            err.code == ErrorCode::AuthenticationRequired && !err.is_business_authentication()
        }) && !sent
            && self
                .auth_tree
                .ensure_l1_reauth(&mut rt, observed_gen)
                .await
                .is_ok()
        {
            let mut replay_rt = self.open_call(mode, false);
            let replayed = op(self, &mut replay_rt).await;
            return (replayed, replay_rt.has_sent_write());
        }
        (first, sent)
    }

    fn cleanup_write_failure(&self, mode: ConnectionMode, error: &crate::error::UbaaError) {
        if error.is_main_session_invalidated() {
            let mut rt = self.open_call(mode, false);
            let _ = rt.clear_with(|| {});
        } else if error.is_business_authentication() {
            self.state_for(mode).feature_state.clear();
        }
        let _ = self.guard_latest_session_ownership();
    }
}
