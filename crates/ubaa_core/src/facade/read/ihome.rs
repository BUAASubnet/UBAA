//! iHome 宿主入口，所有协议与凭据留在 Core。
#![allow(clippy::missing_errors_doc)]
use super::command_executor::WriteCommandSpec;
use super::types::Operation;
use super::{RoutedResult, UbaaClient};
use crate::auth::tree::SubsystemKind;
use crate::domain::{
    ConnectionMode, IhomeAppeal, IhomeConfig, IhomeCreateAppealRequest, IhomeNotice, IhomePage,
    IhomePendingEvaluationDepartment, IhomeQuery, IhomeReaction, IhomeSubmitEvaluationRequest,
    ReadonlyFeature,
};
use crate::error::{Result, UbaaError};
use crate::features::ihome;
use crate::repository::{MemoryReadGeneration, MemoryResourceKey, Repository, SingleflightKey};
use crate::routing::domains::RouteTarget;
use crate::runtime::ClientRuntime;
use crate::time::RealTimestamp;
use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

const DOMAIN: &str = "ihome";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
struct IhomeReadScope {
    memory: MemoryReadGeneration,
    routing: u64,
}

fn write_spec() -> WriteCommandSpec<'static> {
    WriteCommandSpec {
        target: RouteTarget::Feature(ReadonlyFeature::Ihome),
        subsystem: Some(SubsystemKind::Ihome),
        impacts: Vec::new(),
        extra_queries: Vec::new(),
        singleflight_domains: &[DOMAIN],
        resource_name: DOMAIN,
    }
}

impl UbaaClient {
    pub async fn ihome_page(&self, query: IhomeQuery) -> RoutedResult<IhomePage> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            ihome::get_page(&mut self.runtime_for(route.mode), &query).await
        );
        self.finish_routed(route, result)
    }
    pub async fn ihome_detail(&self, id: i64, mine: bool) -> RoutedResult<IhomeAppeal> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            ihome::get_detail(&mut self.runtime_for(route.mode), id, mine).await
        );
        self.finish_routed(route, result)
    }
    pub async fn ihome_config(&self) -> RoutedResult<IhomeConfig> {
        self.ihome_shared_read("config", |repo, mut runtime, scope| async move {
            Self::ihome_config_on_route(&repo, &mut runtime, scope).await
        })
        .await
    }
    pub async fn ihome_notices(&self) -> RoutedResult<Vec<IhomeNotice>> {
        self.ihome_shared_read("notices", |_, mut runtime, _| async move {
            ihome::get_notices(&mut runtime).await
        })
        .await
    }

    fn ihome_read_scope(&self) -> IhomeReadScope {
        IhomeReadScope {
            memory: self.repository.memory_generation(DOMAIN),
            routing: self.route_generation.load(Ordering::Acquire),
        }
    }

    async fn ihome_config_on_route(
        repo: &Repository,
        runtime: &mut ClientRuntime,
        scope: IhomeReadScope,
    ) -> Result<IhomeConfig> {
        let route = runtime.mode();
        let auth = runtime.authentication_generation();
        let key =
            MemoryResourceKey::new(DOMAIN, format!("config:{route:?}:{auth}:{}", scope.routing));
        if let Some(cached) = repo.get_memory_json(&key, scope.memory, RealTimestamp::now()) {
            return Ok(cached);
        }
        let data = ihome::get_config(runtime).await?;
        runtime.check_authentication_scope()?;
        repo.put_memory_json(
            key,
            scope.memory,
            &data,
            Duration::from_mins(1),
            RealTimestamp::now(),
        );
        Ok(data)
    }

    async fn ihome_shared_read<T, F>(
        &self,
        name: &str,
        read: impl Fn(Arc<Repository>, ClientRuntime, IhomeReadScope) -> F + Send + Sync + 'static,
    ) -> RoutedResult<T>
    where
        T: Clone + Send + Sync + 'static,
        F: std::future::Future<Output = Result<T>> + Send + 'static,
    {
        let scope = self.ihome_read_scope();
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let initial_auth = self
            .state_for(route.resolution.mode)
            .authentication_generation();
        let key = SingleflightKey::new(
            DOMAIN,
            format!(
                "{name}:{scope:?}:{:?}:{initial_auth}",
                route.resolution.mode
            ),
        );
        let mut started = false;
        let (mut resolved_route, result) = self
            .repository
            .singleflight()
            .run(key, |_cancel| {
                started = true;
                let client = self.clone_shared_handle();
                async move {
                    let (next_route, outcome) = crate::facade::routing::read_with_fallback!(
                        client,
                        route,
                        async {
                            let runtime = client.runtime_for(route.mode);
                            if client.ihome_read_scope() != scope {
                                return Err(UbaaError::replaced_session());
                            }
                            let auth = runtime.authentication_generation();
                            let data = read(Arc::clone(&client.repository), runtime, scope).await?;
                            Ok((data, auth))
                        }
                        .await
                    );
                    Ok((next_route, outcome))
                }
            })
            .await
            .unwrap_or_else(|error| (route.resolution, Err(error)));
        resolved_route.auth_recovered &= started;
        resolved_route.switched_fallback &= started;
        let result = result.and_then(|(data, auth)| {
            if self.ihome_read_scope() != scope
                || self
                    .state_for(resolved_route.mode)
                    .authentication_generation()
                    != auth
            {
                return Err(UbaaError::replaced_session());
            }
            Ok(data)
        });
        self.finish_routed(resolved_route, result)
    }
    pub async fn ihome_notice(&self, id: i64) -> RoutedResult<IhomeNotice> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            ihome::get_notice(&mut self.runtime_for(route.mode), id).await
        );
        self.finish_routed(route, result)
    }
    /// 在确认的路线提交一次新诉求。
    pub async fn ihome_create_appeal(
        &self,
        request: IhomeCreateAppealRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<()> {
        self.execute_command_write_if_route_matches(write_spec(), expected_route, move |rt| {
            let request = request.clone();
            Box::pin(async move {
                rt.begin_non_idempotent_operation();
                ihome::create_appeal(rt, &request).await
            })
        })
        .await
    }

    /// 查询这条诉求的下一个待评价部门。
    pub async fn ihome_wait_evaluation_department(
        &self,
        appeal_id: i64,
    ) -> RoutedResult<Option<IhomePendingEvaluationDepartment>> {
        self.ihome_shared_read(
            &format!("wait_department:{appeal_id}"),
            move |_, mut runtime, _| async move {
                ihome::get_wait_evaluation_department(&mut runtime, appeal_id).await
            },
        )
        .await
    }

    /// 提交一次评价，成功后尝试获取下一个待评价部门。
    pub async fn ihome_submit_evaluation(
        &self,
        request: IhomeSubmitEvaluationRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<Option<IhomePendingEvaluationDepartment>> {
        self.execute_command_write_if_route_matches(write_spec(), expected_route, move |rt| {
            let request = request.clone();
            Box::pin(async move {
                rt.begin_non_idempotent_operation();
                ihome::submit_evaluation(rt, &request).await
            })
        })
        .await
    }

    /// 用户在阅读《用户须知》并显式点击同意后提交一次 `POST /api/user_agree`，发后不自动重试。
    pub async fn ihome_accept_agreement(&self) -> RoutedResult<()> {
        self.execute_command_write(write_spec(), move |rt| {
            Box::pin(async move {
                rt.begin_non_idempotent_operation();
                ihome::accept_agreement(rt).await
            })
        })
        .await
    }
    /// 用户确认后通过 `CommandExecutor` 提交一次并回读目标状态（`&self`）；结果未知语义已移除，POST 后不重试。
    pub async fn ihome_set_reaction(
        &self,
        id: i64,
        reaction: IhomeReaction,
        enabled: bool,
        expected_route: ConnectionMode,
    ) -> RoutedResult<IhomeAppeal> {
        self.execute_command_write_if_route_matches(write_spec(), expected_route, move |rt| {
            Box::pin(async move {
                rt.begin_non_idempotent_operation();
                ihome::set_reaction(rt, id, reaction, enabled).await
            })
        })
        .await
    }
}

#[cfg(all(test, feature = "test-support"))]
mod tests {
    use super::*;

    use crate::error::Result;
    use crate::facade::testing::{
        EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport,
        zero_byte_connect_error,
    };
    use std::sync::Arc;
    use tokio::sync::Notify;

    use crate::facade::testing::TestProbe;

    use crate::facade::testing::FnTransport;
    fn config(
        label: &'static str,
        requests: Arc<std::sync::atomic::AtomicUsize>,
    ) -> impl HttpTransport + Clone {
        FnTransport(move |request: HttpRequest| {
            let data = if request.url.contains("general_set_more") {
                requests.fetch_add(1, Ordering::SeqCst);
                serde_json::json!([{ "key": "fabulous_show", "value": label }])
            } else {
                serde_json::json!({"SQLB": []})
            };
            Ok(HttpResponse::new(
                200,
                request.url,
                serde_json::to_vec(
                    &serde_json::json!({"code": 20000, "success": true, "data": data}),
                )
                .unwrap(),
            ))
        })
    }

    #[tokio::test]
    async fn config缓存只在本路线本次认证中复用() {
        let root = ubaa_test_support::test_temp_dir("ubaa_ihome_config_route").unwrap();
        let direct_requests = Arc::default();
        let webvpn_requests = Arc::default();
        let client = UbaaClient::with_routing(
            config("直连配置", Arc::clone(&direct_requests)),
            config("网关配置", Arc::clone(&webvpn_requests)),
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            TestProbe::Fixed(crate::facade::NetworkState::Campus),
        )
        .unwrap();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let mut runtime = client.open_call(route, false);
            runtime.refresh_authentication(&mut || {}).unwrap();
            let state = runtime.feature_state();
            assert!(
                state
                    .ihome
                    .store(state.ihome.snapshot().0, "fixture".into())
            );
        }
        crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
        assert_eq!(
            client.ihome_config().await.unwrap().data.support_label,
            "直连配置"
        );

        crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        let webvpn = client.ihome_config().await.unwrap();
        assert_eq!(webvpn.resolution.mode, ConnectionMode::WebVpn);
        assert_eq!(webvpn.data.support_label, "网关配置");
        assert_eq!(
            client.ihome_config().await.unwrap().data.support_label,
            "网关配置"
        );
        assert_eq!(webvpn_requests.load(Ordering::SeqCst), 1);

        client
            .state_for(ConnectionMode::WebVpn)
            .renew_authentication_generation();
        assert_eq!(
            client.ihome_config().await.unwrap().data.support_label,
            "网关配置"
        );
        assert_eq!(webvpn_requests.load(Ordering::SeqCst), 2);
        assert_eq!(direct_requests.load(Ordering::SeqCst), 1);
    }

    struct Notices {
        direct: bool,
        fail_vpn: bool,
        entered: Arc<Notify>,
        release: Arc<Notify>,
    }
    #[async_trait::async_trait]
    impl HttpTransport for Notices {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            if self.direct {
                self.entered.notify_one();
                self.release.notified().await;
                return Err(zero_byte_connect_error("合成 iHome 直连失败"));
            }
            if self.fail_vpn {
                return Err(zero_byte_connect_error("合成 iHome 网关失败"));
            }
            Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":20000,"success":true,"data":[]}"#.to_vec(),
            ))
        }
    }

    #[tokio::test]
    async fn notices_follower_uses_leaders_webvpn_route() {
        for fail_vpn in [false, true] {
            shared_notices(fail_vpn).await;
        }
    }

    async fn shared_notices(fail_vpn: bool) {
        let root = ubaa_test_support::test_temp_dir("ubaa_ihome_follower").unwrap();
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let transport = |direct| Notices {
            direct,
            fail_vpn,
            entered: Arc::clone(&entered),
            release: Arc::clone(&release),
        };
        let client = UbaaClient::with_routing(
            transport(true),
            transport(false),
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            None,
            TestProbe::Fixed(crate::facade::NetworkState::Campus),
        )
        .unwrap();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let mut runtime = client.open_call(route, false);
            runtime.refresh_authentication(&mut || {}).unwrap();
            let state = runtime.feature_state();
            assert!(
                state
                    .ihome
                    .store(state.ihome.snapshot().0, "fixture".into())
            );
        }

        let mut leader = std::pin::pin!(client.ihome_notices());
        tokio::time::timeout(std::time::Duration::from_secs(2), async {
            tokio::select! {
                result = &mut leader => panic!("直连请求未等待：{result:?}"),
                () = entered.notified() => {},
            }
        })
        .await
        .unwrap();
        let mut follower = std::pin::pin!(client.ihome_notices());
        std::future::poll_fn(|cx| {
            assert!(std::future::Future::poll(follower.as_mut(), cx).is_pending());
            std::task::Poll::Ready(())
        })
        .await;
        release.notify_one();
        let (leader, follower) = tokio::time::timeout(std::time::Duration::from_secs(2), async {
            tokio::join!(leader, follower)
        })
        .await
        .unwrap();
        for (result, started) in [(leader, true), (follower, false)] {
            let route = if fail_vpn {
                result.unwrap_err().resolution.unwrap()
            } else {
                result.unwrap().resolution
            };
            assert_eq!(route.mode, ConnectionMode::WebVpn);
            assert!(route.diagnostic.used_fallback);
            assert_eq!(route.switched_fallback, started);
        }
    }
}
