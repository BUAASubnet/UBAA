//! 评教 typed preflight 与 `&self` 直接提交入口。

use crate::cache::{CacheInvalidation, CacheQuery};
use crate::domain::{
    ConnectionMode, EvaluationBatchResult, EvaluationCourseOutcome, EvaluationSubmitCoursesRequest,
    EvaluationSubmitPreflight, ReadonlyFeature,
};
use crate::facade::routing::read_with_fallback;
use crate::routing::domains::RouteTarget;

use super::super::client::UbaaClient;
use super::super::command_executor::{WriteCacheEffect, WriteCommandSpec};
use super::super::types::{Operation, RoutedError, RoutedResult};

impl UbaaClient {
    /// fresh 读取完整 Core authority 并复核全部 typed 目标，不发送写请求。
    ///
    /// # Errors
    /// 参数校验失败、路线不可达、未认证或上游读取失败时返回错误。
    pub async fn preflight_evaluation_submit_courses(
        &self,
        request: &EvaluationSubmitCoursesRequest,
    ) -> RoutedResult<EvaluationSubmitPreflight> {
        validate_request(request)?;
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Evaluation))
            .await?;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            let mut rt = self.runtime_for(resolution.mode);
            crate::features::evaluation::preflight_submit_courses(&mut rt, request).await
        });
        self.finish_routed(resolution, result)
    }

    /// 直接提交评教并失效 `EvaluationCurrent` 与推进 `mutation_seq`。
    ///
    /// # Errors
    /// 参数校验失败、未认证或评教提交失败时返回错误。
    pub async fn evaluation_submit_courses(
        &self,
        request: EvaluationSubmitCoursesRequest,
    ) -> RoutedResult<EvaluationBatchResult> {
        self.evaluation_submit_courses_inner(request, None).await
    }

    /// 仅当唯一权威路线解析与调用方预期一致时执行 fresh commit。
    ///
    /// # Errors
    /// 参数无效、路线已变化或提交失败时返回错误。
    pub async fn evaluation_submit_courses_if_route_matches(
        &self,
        request: EvaluationSubmitCoursesRequest,
        expected_route: ConnectionMode,
    ) -> RoutedResult<EvaluationBatchResult> {
        self.evaluation_submit_courses_inner(request, Some(expected_route))
            .await
    }

    async fn evaluation_submit_courses_inner(
        &self,
        request: EvaluationSubmitCoursesRequest,
        expected_route: Option<ConnectionMode>,
    ) -> RoutedResult<EvaluationBatchResult> {
        validate_request(&request)?;
        let req = request.clone();
        self.execute_command_write_classified(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Evaluation),
                subsystem: Some(crate::auth::tree::SubsystemKind::Evaluation),
                impacts: vec![CacheInvalidation::Evaluation],
                extra_queries: vec![CacheQuery::EvaluationCurrent],
                singleflight_domains: &["evaluation"],
                resource_name: "evaluation",
            },
            expected_route,
            move |rt| {
                let req = req.clone();
                Box::pin(async move {
                    rt.begin_non_idempotent_operation();
                    crate::features::evaluation::submit_courses(rt, req).await
                })
            },
            evaluation_cache_effect,
        )
        .await
    }
}

fn evaluation_cache_effect(
    result: &crate::error::Result<EvaluationBatchResult>,
    sent: bool,
) -> WriteCacheEffect {
    let may_have_changed = match result {
        Ok(batch) => batch.items.iter().any(|item| {
            matches!(
                item.outcome,
                EvaluationCourseOutcome::Success | EvaluationCourseOutcome::OutcomeUnknown
            )
        }),
        Err(_) => sent,
    };
    if may_have_changed {
        WriteCacheEffect::Reconcile
    } else {
        WriteCacheEffect::Preserve
    }
}

fn validate_request(
    request: &EvaluationSubmitCoursesRequest,
) -> std::result::Result<(), RoutedError> {
    crate::features::evaluation::validate_submit_courses_request(request).map_err(|error| {
        RoutedError {
            error,
            resolution: None,
        }
    })
}
