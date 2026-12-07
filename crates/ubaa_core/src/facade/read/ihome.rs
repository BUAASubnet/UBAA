//! iHome 宿主入口，所有协议与凭据留在 Core。
#![allow(clippy::missing_errors_doc)]
use super::command_executor::WriteCommandSpec;
use super::types::Operation;
use super::{RoutedResult, UbaaClient};
use crate::auth::tree::SubsystemKind;
use crate::domain::{
    ConnectionMode, IhomeAppeal, IhomeConfig, IhomeNotice, IhomePage, IhomeQuery, IhomeReaction,
    ReadonlyFeature,
};
use crate::features::ihome;
use crate::routing::domains::RouteTarget;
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
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let mem_key = crate::repository::MemoryResourceKey::new("ihome", "config");
        let (resolved_route, result) = if let Some(cached) = self
            .repository
            .get_memory_json::<IhomeConfig>(&mem_key, std::time::Instant::now())
        {
            (route, Ok(cached))
        } else {
            let sf_key = crate::repository::SingleflightKey::new(
                "ihome",
                format!("config:{:?}", route.mode),
            );
            let result = self
                .repository
                .singleflight()
                .run(sf_key, |_cancel| async {
                    let (next_route, outcome) = crate::facade::routing::read_with_fallback!(
                        self,
                        route,
                        ihome::get_config(&mut self.runtime_for(route.mode)).await
                    );
                    outcome.map(|data| (data, next_route.mode))
                })
                .await;
            if let Ok((ref value, _)) = result {
                self.repository.put_memory_json(
                    mem_key,
                    value,
                    std::time::Duration::from_mins(1),
                    std::time::Instant::now(),
                );
            }
            singleflight_route(route, result)
        };
        self.finish_routed(resolved_route, result)
    }
    pub async fn ihome_notices(&self) -> RoutedResult<Vec<IhomeNotice>> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let sf_key =
            crate::repository::SingleflightKey::new("ihome", format!("notices:{:?}", route.mode));
        let result = self
            .repository
            .singleflight()
            .run(sf_key, |_cancel| async {
                let (next_route, outcome) = crate::facade::routing::read_with_fallback!(
                    self,
                    route,
                    ihome::get_notices(&mut self.runtime_for(route.mode)).await
                );
                outcome.map(|data| (data, next_route.mode))
            })
            .await;
        let (resolved_route, result) = singleflight_route(route, result);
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
    /// 用户确认后通过 `CommandExecutor` 提交一次并回读目标状态（`&self`）；结果未知语义已移除，POST 后不重试。
    pub async fn ihome_set_reaction(
        &self,
        id: i64,
        reaction: IhomeReaction,
        enabled: bool,
        expected_route: ConnectionMode,
    ) -> RoutedResult<IhomeAppeal> {
        self.execute_command_write_if_route_matches(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Ihome),
                subsystem: Some(SubsystemKind::Ihome),
                impacts: Vec::new(),
                extra_queries: Vec::new(),
                singleflight_domains: &["ihome"],
                resource_name: "ihome",
            },
            expected_route,
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    ihome::set_reaction(rt, id, reaction, enabled).await
                })
            },
        )
        .await
    }

    /// 纯 `Auto` 路由模式下的 iHome 表态直写（无需调用方传 `expected_route`）。
    pub async fn ihome_set_reaction_auto(
        &self,
        id: i64,
        reaction: IhomeReaction,
        enabled: bool,
    ) -> RoutedResult<IhomeAppeal> {
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Ihome),
                subsystem: Some(SubsystemKind::Ihome),
                impacts: Vec::new(),
                extra_queries: Vec::new(),
                singleflight_domains: &["ihome"],
                resource_name: "ihome",
            },
            move |rt| {
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    ihome::set_reaction(rt, id, reaction, enabled).await
                })
            },
        )
        .await
    }
}

fn singleflight_route<T>(
    mut route: crate::connection::RouteResolution,
    result: crate::error::Result<(T, ConnectionMode)>,
) -> (crate::connection::RouteResolution, crate::error::Result<T>) {
    let result = result.map(|(data, mode)| {
        if route.mode != mode {
            route.mode = mode;
            route.diagnostic.mode = mode;
            route.diagnostic.used_fallback = true;
        }
        data
    });
    (route, result)
}

#[cfg(all(test, feature = "test-contract"))]
mod tests {
    use super::*;
    use crate::connection::{GatewayProbe, NetworkState};
    use crate::error::Result;
    use crate::facade::testing::{
        FileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
        zero_byte_connect_error,
    };
    use std::sync::Arc;
    use tokio::sync::Notify;

    struct Campus;
    impl GatewayProbe for Campus {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            NetworkState::Campus
        }
    }

    struct Notices {
        direct: bool,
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
            Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":20000,"success":true,"data":[]}"#.to_vec(),
            ))
        }
    }

    #[tokio::test]
    async fn notices_follower_uses_leaders_webvpn_route() {
        let root = crate::test_tmp::test_temp_dir("ubaa_ihome_follower").unwrap();
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let transport = |direct| Notices {
            direct,
            entered: Arc::clone(&entered),
            release: Arc::clone(&release),
        };
        let client = UbaaClient::with_routing(
            transport(true),
            transport(false),
            FileSessionStore::new(&root).unwrap(),
            RouteConfig::default(),
            Campus,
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
        for result in [leader, follower] {
            let routed = result.unwrap();
            assert_eq!(routed.resolution.mode, ConnectionMode::WebVpn);
            assert!(routed.resolution.diagnostic.used_fallback);
        }
    }
}
