//! 直接执行写命令中心（`CommandExecutor`）：
//! - 全 `&self` 并发接口，不持有两阶段 `WriteIntent` 或 `PendingWrite`；
//! - 写前 401/SSO 单飞重放 1 次；
//! - 仅当未发送 TCP POST 字节且非 `DIRECT_ONLY` 遇 0 字节连接失败或明确 69 字节校园网拦截页时，
//!   在命令级切换至 `WebVPN` 并从头重建整条命令（含重新获取与会话绑定的提交令牌）；
//! - 一旦进入 POST 发送（`reqwest::retry::never()`），永不切换路线也不自动重试，按具体业务保留结果或执行只读核对；
//! - 写成功后立即 `repository.invalidate(...)` 推进 `control.mutation_seq`、写入 `scope_watermarks`、
//!   取消在途陈旧 `QuerySingleflight` 并触发静默事件推送。

use futures_util::future::BoxFuture;

use crate::auth::tree::SubsystemKind;
use crate::cache::{CacheInvalidation, CacheQuery};
use crate::domain::ConnectionMode;
use crate::error::Result;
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
    pub(crate) singleflight_domains: &'a [&'static str],
    pub(crate) resource_name: &'a str,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum WriteCacheEffect {
    Preserve,
    Invalidate,
    Reconcile,
}

fn invalidate_on_success<T>(result: &Result<T>, _: bool) -> WriteCacheEffect {
    if result.is_ok() {
        WriteCacheEffect::Invalidate
    } else {
        WriteCacheEffect::Preserve
    }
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
        self.execute_command_write_opt_route(spec, Some(expected_route), op)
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
        self.execute_command_write_classified(spec, expected_route, op, invalidate_on_success)
            .await
    }

    pub(crate) async fn execute_command_write_classified<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        expected_route: Option<ConnectionMode>,
        op: F,
        cache_effect: fn(&Result<T>, bool) -> WriteCacheEffect,
    ) -> RoutedResult<T>
    where
        F: for<'a> Fn(&'a mut ClientRuntime) -> BoxFuture<'a, Result<T>> + Send + Sync,
    {
        self.execute_command_write_inner(spec, expected_route, cache_effect, move |_client, rt| {
            op(rt)
        })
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
        self.execute_command_write_inner(spec, None, invalidate_on_success, op)
            .await
    }

    async fn execute_command_write_inner<T, F>(
        &self,
        spec: WriteCommandSpec<'_>,
        expected_route: Option<ConnectionMode>,
        cache_effect: fn(&Result<T>, bool) -> WriteCacheEffect,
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

        let (first_res, first_sent, obs) = self
            .run_write_once_with_reauth(resolution.mode, selection.use_fast_connect, &op)
            .await;

        let (final_res, final_sent) = match first_res {
            Err(error)
                if expected_route.is_none()
                    && !first_sent
                    && selection.allow_webvpn_fallback
                    && should_fallback_to_webvpn(&error, direct_only, resolution.policy) =>
            {
                let domain = obs
                    .failure_domain
                    .as_deref()
                    .or_else(|| domains_for(spec.target).first().copied());
                resolution.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.mode = ConnectionMode::WebVpn;
                resolution.diagnostic.used_fallback = true;
                if let Err(error) = Box::pin(self.prepare_webvpn_fallback(domain)).await {
                    return Err(super::routing::routed_error(error, resolution));
                }
                let (vpn_res, vpn_sent, _) = self
                    .run_write_once_with_reauth(ConnectionMode::WebVpn, false, &op)
                    .await;
                (vpn_res, vpn_sent)
            }
            result => (result, first_sent),
        };

        let effect = cache_effect(&final_res, final_sent);
        self.apply_write_cache_effect(resolution.mode, &spec, effect);

        match final_res {
            Ok(value) => Ok(Routed {
                data: value,
                resolution,
            }),
            Err(error) => {
                self.cleanup_write_failure(resolution.mode, &error);
                Err(super::routing::routed_error(error, resolution))
            }
        }
    }

    pub(super) fn apply_write_cache_effect(
        &self,
        mode: ConnectionMode,
        spec: &WriteCommandSpec<'_>,
        effect: WriteCacheEffect,
    ) {
        if effect != WriteCacheEffect::Preserve && self.guard_latest_session_ownership().is_ok() {
            self.invalidate_write_cache(
                mode,
                spec.resource_name,
                &spec.impacts,
                &spec.extra_queries,
                spec.singleflight_domains,
                effect == WriteCacheEffect::Reconcile,
            );
        }
    }

    pub(super) fn invalidate_after_write(
        &self,
        mode: ConnectionMode,
        resource: &str,
        impacts: &[CacheInvalidation],
        extra_queries: &[CacheQuery],
        domains: &[&'static str],
    ) {
        self.invalidate_write_cache(mode, resource, impacts, extra_queries, domains, false);
    }

    fn invalidate_write_cache(
        &self,
        mode: ConnectionMode,
        resource: &str,
        impacts: &[CacheInvalidation],
        extra_queries: &[CacheQuery],
        domains: &[&'static str],
        reconcile: bool,
    ) {
        let event = match self
            .repository
            .invalidate(mode, impacts, extra_queries, domains)
        {
            Ok(mutation_seq) if !reconcile => CoreEvent::ResourceUpdated {
                scope_key: None,
                resource: resource.to_owned(),
                mutation_seq,
                batch_final: true,
            },
            result => CoreEvent::ResourceNeedsRefresh {
                resource: resource.to_owned(),
                mutation_seq: result.ok(),
            },
        };
        self.events.emit(event);
    }

    async fn run_write_once_with_reauth<T, F>(
        &self,
        mode: ConnectionMode,
        fast_connect: bool,
        op: &F,
    ) -> (
        Result<T>,
        bool,
        crate::transport::context::TaskNetworkObservation,
    )
    where
        F: for<'a> Fn(&'a UbaaClient, &'a mut ClientRuntime) -> BoxFuture<'a, Result<T>>
            + Send
            + Sync,
    {
        let observed_gen = self.auth_tree.l1_gate(mode).current_gen();
        let mut rt = self.open_call(mode, fast_connect);
        let session = rt.session_stamp();
        let (mut first, obs) = crate::transport::context::with_task_observation(async {
            Box::pin(self.ensure_route_owner(mode)).await?;
            crate::facade::operation_control::with_fast_connect(fast_connect, op(self, &mut rt))
                .await
        })
        .await;
        let sent = rt.has_sent_write();
        if first
            .as_ref()
            .is_err_and(crate::error::UbaaError::permits_primary_reauth)
            && !sent
            && self.guard_latest_session_ownership().is_ok()
            && Box::pin(self.try_l1_reauth_for_read(mode, observed_gen)).await
        {
            let mut replay_rt = self.open_call(mode, fast_connect);
            let session = replay_rt.session_stamp();
            let (mut replayed, obs) = crate::transport::context::with_task_observation(async {
                Box::pin(self.ensure_route_owner(mode)).await?;
                crate::facade::operation_control::with_fast_connect(
                    fast_connect,
                    op(self, &mut replay_rt),
                )
                .await
            })
            .await;
            if let Err(error) = &mut replayed {
                error.record_invalid_session(session);
            }
            return (replayed, replay_rt.has_sent_write(), obs);
        }
        if let Err(error) = &mut first {
            error.record_invalid_session(session);
        }
        (first, sent, obs)
    }

    fn cleanup_write_failure(&self, mode: ConnectionMode, error: &crate::error::UbaaError) {
        if let Some(session) = error.invalid_session() {
            let mut rt = self.open_call(mode, false);
            let _ = rt.clear_with_session(session, || {});
        }
        let _ = self.guard_latest_session_ownership();
    }
}

#[cfg(all(test, feature = "test-contract"))]
mod tests {
    use super::*;
    use crate::connection::{GatewayProbe, NetworkState};
    use crate::domain::ReadonlyFeature;
    use crate::error::ErrorCode;
    use crate::facade::testing::{
        FileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
        zero_byte_connect_error,
    };

    struct OffCampus;
    impl GatewayProbe for OffCampus {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            NetworkState::OffCampus
        }
    }

    struct Offline;
    #[async_trait::async_trait]
    impl HttpTransport for Offline {
        async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
            panic!("合成路线测试只注入命令尝试结果");
        }
    }

    fn client(root: &std::path::Path) -> UbaaClient {
        UbaaClient::with_routing(
            Offline,
            Offline,
            FileSessionStore::new(root).unwrap(),
            RouteConfig::default(),
            OffCampus,
        )
        .unwrap()
    }

    #[tokio::test]
    async fn 远端写成功而缓存失效失败时返回原结果并通知只读核对() {
        use crate::cache::{CacheKey, CacheLimits, OfflineRepository};
        use std::sync::atomic::{AtomicUsize, Ordering};
        let root = crate::test_tmp::test_temp_dir("ubaa_write_cache_failure").unwrap();
        let client = client(&root);
        let repo = OfflineRepository::open(
            &root,
            "0123456789abcdef0123456789abcdef",
            CacheKey::new([2; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        client.bind_sqlite_repository(repo);
        let mut events = client.subscribe_events();
        let sends = AtomicUsize::new(0);
        let result = client
            .execute_command_write(
                WriteCommandSpec {
                    target: RouteTarget::Feature(ReadonlyFeature::Bykc),
                    subsystem: None,
                    impacts: vec![CacheInvalidation::Bykc { course_id: 0 }],
                    extra_queries: vec![],
                    singleflight_domains: &["bykc"],
                    resource_name: "bykc",
                },
                |_| {
                    sends.fetch_add(1, Ordering::SeqCst);
                    Box::pin(async { Ok(3) })
                },
            )
            .await
            .unwrap();
        assert_eq!(result.data, 3);
        assert_eq!(sends.load(Ordering::SeqCst), 1);
        assert_eq!(
            events.try_recv(),
            Some(CoreEvent::ResourceNeedsRefresh {
                resource: "bykc".to_owned(),
                mutation_seq: None,
            })
        );
    }

    #[tokio::test]
    async fn command_connects_fast_and_records_only_observed_host() {
        let root = crate::test_tmp::test_temp_dir("ubaa_command_failure_domain").unwrap();
        let client = client(&root);
        client
            .open_call(ConnectionMode::WebVpn, false)
            .refresh_authentication(&mut || {})
            .unwrap();

        let result = client
            .execute_command_write(
                WriteCommandSpec {
                    target: RouteTarget::Feature(ReadonlyFeature::SpocClassroom),
                    subsystem: None,
                    impacts: Vec::new(),
                    extra_queries: Vec::new(),
                    singleflight_domains: &[],
                    resource_name: "spoc_classroom",
                },
                |rt| {
                    Box::pin(async {
                        if rt.mode() == ConnectionMode::Direct {
                            assert!(rt.ctx.use_fast_connect);
                            crate::transport::context::record_task_failure_domain(
                                "yjapi.msa.buaa.edu.cn",
                            );
                            return Err(zero_byte_connect_error("合成直连未建连"));
                        }
                        assert!(!rt.ctx.use_fast_connect);
                        Ok(())
                    })
                },
            )
            .await
            .unwrap();
        assert_eq!(result.resolution.mode, ConnectionMode::WebVpn);
        assert_eq!(
            client
                .resolve_route_for_feature(ReadonlyFeature::SpocClassroom)
                .await
                .mode,
            ConnectionMode::WebVpn
        );
        assert_eq!(
            client
                .resolve_route_for_feature(ReadonlyFeature::Spoc)
                .await
                .mode,
            ConnectionMode::Direct
        );
    }

    #[tokio::test]
    async fn read_fallback_without_webvpn_session_does_not_remember_domain() {
        let root = crate::test_tmp::test_temp_dir("ubaa_read_fallback_no_session").unwrap();
        let client = client(&root);
        let mut route = client
            .resolve_route_for_feature(ReadonlyFeature::Spoc)
            .await;
        let obs = crate::transport::context::TaskNetworkObservation {
            failure_domain: Some("spoc.buaa.edu.cn".into()),
            reached_domains: std::collections::BTreeSet::new(),
        };
        let result = client
            .prepare_read_fallback_obs(
                &mut route,
                &Err::<(), _>(zero_byte_connect_error("合成直连未建连")),
                &obs,
            )
            .await;
        assert_eq!(result.unwrap_err().code, ErrorCode::AuthenticationRequired);
        assert_eq!(
            client
                .resolve_route_for_feature(ReadonlyFeature::Spoc)
                .await
                .mode,
            ConnectionMode::Direct
        );
    }
}
