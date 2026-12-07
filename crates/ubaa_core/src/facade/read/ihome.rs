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
        let mut resolved_route = route;
        let result = if let Some(cached) = self
            .repository
            .get_memory_json::<IhomeConfig>(&mem_key, std::time::Instant::now())
        {
            Ok(cached)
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
                    resolved_route = next_route;
                    outcome
                })
                .await;
            if let Ok(ref value) = result {
                self.repository.put_memory_json(
                    mem_key,
                    value,
                    std::time::Duration::from_mins(1),
                    std::time::Instant::now(),
                );
            }
            result
        };
        self.finish_routed(resolved_route, result)
    }
    pub async fn ihome_notices(&self) -> RoutedResult<Vec<IhomeNotice>> {
        let route = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Ihome))
            .await?;
        let sf_key =
            crate::repository::SingleflightKey::new("ihome", format!("notices:{:?}", route.mode));
        let mut resolved_route = route;
        let result = self
            .repository
            .singleflight()
            .run(sf_key, |_cancel| async {
                let (next_route, outcome) = crate::facade::routing::read_with_fallback!(
                    self,
                    route,
                    ihome::get_notices(&mut self.runtime_for(route.mode)).await
                );
                resolved_route = next_route;
                outcome
            })
            .await;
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
