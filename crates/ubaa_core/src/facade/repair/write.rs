use crate::auth::tree::SubsystemKind;
use crate::domain::{
    ConnectionMode, ReadonlyFeature, RepairCreateInput, RepairCreated, RepairListQuery,
    RepairReviewInput, RepairReviewView,
};
use crate::routing::domains::RouteTarget;

use super::super::command_executor::{WriteCacheEffect, WriteCommandSpec};
use super::super::{RoutedResult, UbaaClient};

fn repair_cache_effect<T>(_: &crate::error::Result<T>, _: bool) -> WriteCacheEffect {
    WriteCacheEffect::Preserve
}

impl UbaaClient {
    fn clear_repair_targets(&self) {
        for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            self.state_for(mode).feature_state.repair().clear();
        }
    }

    /// 单次提交新建报修或咨询诉求，并按 fresh 列表回读确认结果。
    ///
    /// # Errors
    /// 输入、路线、认证、表单结构或写入确认失败时返回带路线的错误；已发送但无法确认时返回 `OutcomeUnknown`。
    pub async fn repair_create(
        &self,
        input: RepairCreateInput,
        expected_route: ConnectionMode,
    ) -> RoutedResult<RepairCreated> {
        let spec = WriteCommandSpec {
            target: RouteTarget::Feature(ReadonlyFeature::Repair),
            subsystem: Some(SubsystemKind::Repair),
            impacts: Vec::new(),
            extra_queries: Vec::new(),
            singleflight_domains: &["repair"],
            resource_name: "repair",
        };
        let result = self
            .execute_command_write_classified(
                spec,
                Some(expected_route),
                move |runtime| {
                    let input = input.clone();
                    Box::pin(
                        async move { crate::features::repair::write::create(runtime, input).await },
                    )
                },
                repair_cache_effect,
            )
            .await;
        self.clear_repair_targets();
        result
    }

    /// 单次提交评价，并在同一评价页 fresh 回读确认。
    ///
    /// # Errors
    /// 输入、目标、路线、认证、评价页结构或写入确认失败时返回带路线的错误；已发送但无法确认时返回 `OutcomeUnknown`。
    pub async fn repair_review_submit(
        &self,
        query: RepairListQuery,
        input: RepairReviewInput,
        expected_route: ConnectionMode,
    ) -> RoutedResult<RepairReviewView> {
        let spec = WriteCommandSpec {
            target: RouteTarget::Feature(ReadonlyFeature::Repair),
            subsystem: Some(SubsystemKind::Repair),
            impacts: Vec::new(),
            extra_queries: Vec::new(),
            singleflight_domains: &["repair"],
            resource_name: "repair",
        };
        let result = self
            .execute_command_write_classified(
                spec,
                Some(expected_route),
                move |runtime| {
                    let query = query.clone();
                    let input = input.clone();
                    Box::pin(async move {
                        crate::features::repair::write::review_submit(runtime, query, input).await
                    })
                },
                repair_cache_effect,
            )
            .await;
        self.clear_repair_targets();
        result
    }
}
