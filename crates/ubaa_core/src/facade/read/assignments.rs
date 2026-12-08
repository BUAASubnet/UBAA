//! 签到、SPOC 与希冀作业只读入口。

use std::time::SystemTime;

use crate::cache::{CacheCompleteness, CachePayload, CacheQuery};
use crate::domain::{
    JudgeAssignmentDetail, JudgeAssignmentKey, JudgeAssignmentSummary, JudgeAssignmentsDiagnostics,
    ReadonlyFeature, SigninClass, SigninQr, SpocAssignmentDetail, SpocAssignments,
    SpocAssignmentsDiagnostics,
};

use super::super::client::UbaaClient;
use super::super::types::{Operation, RoutedResult};

impl UbaaClient {
    /// 通过签到功能路由查询今日课堂签到状态。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn signin_today(&self) -> RoutedResult<Vec<SigninClass>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Signin))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let date = crate::time::shanghai_compact_date(SystemTime::now());
        let (resolution, result) = crate::facade::routing::read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            let result = crate::features::signin::get_today(&mut runtime).await;
            if result.is_ok() && self.is_readonly_fork {
                runtime.persist_business_session();
            }
            result
        });
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::SigninToday { date },
            CachePayload::SigninToday(routed.data.iter().cloned().map(Into::into).collect()),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 通过签到功能路由获取课堂签到二维码内容，不提交签到。
    ///
    /// # Errors
    /// 课程安排标识、时间偏移、路线、会话或上游响应无效时返回错误。
    pub async fn signin_qr(&self, course_id: &str, offset_ms: u32) -> RoutedResult<SigninQr> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Signin))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::signin::get_qr(
                &mut self.runtime_for(resolution.mode),
                course_id,
                offset_ms
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过 SPOC 路线策略读取当前作业列表。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn spoc_assignments(&self) -> RoutedResult<SpocAssignments> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::spoc::get_assignments(&mut self.runtime_for(resolution.mode)).await
        );
        self.finish_routed(resolution, result)
    }

    /// 读取当前 SPOC 列表，并返回安全的全局页面完成证据。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn spoc_assignments_diagnostics(&self) -> RoutedResult<SpocAssignmentsDiagnostics> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::spoc::get_assignments_diagnostics(
                &mut self.runtime_for(resolution.mode),
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过 SPOC 路线策略读取一项作业详情。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn spoc_assignment(&self, assignment_id: &str) -> RoutedResult<SpocAssignmentDetail> {
        self.spoc_assignment_observed(assignment_id)
            .await
            .map(|routed| super::super::types::Routed {
                data: routed.data.0,
                resolution: routed.resolution,
            })
    }

    /// 返回 SPOC 作业详情和提交记录补读的完整度。
    ///
    /// # Errors
    /// 路线、认证或主详情读取失败时返回原错误。
    pub async fn spoc_assignment_observed(
        &self,
        assignment_id: &str,
    ) -> RoutedResult<(SpocAssignmentDetail, bool)> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Spoc))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::spoc::get_assignment_detail_observed(
                &mut self.runtime_for(resolution.mode),
                assignment_id,
            )
            .await
        );
        let (data, complete) = self.finish_routed(resolution, result)?.data;
        let routed = super::super::types::Routed { data, resolution };
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::SpocDetail {
                assignment_id: assignment_id.to_owned(),
            },
            CachePayload::SpocDetail(Box::new(routed.data.clone())),
            if complete {
                CacheCompleteness::Complete
            } else {
                CacheCompleteness::Partial
            },
        );
        Ok(super::super::types::Routed {
            data: (routed.data, complete),
            resolution,
        })
    }

    /// 通过希冀路线策略读取作业。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn judge_assignments(
        &self,
        include_expired: bool,
    ) -> RoutedResult<Vec<JudgeAssignmentSummary>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Judge))
            .await?;
        let _l2_guard = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Judge)
            .lock()
            .await;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(self, resolution, {
            let mut runtime = self.runtime_for(resolution.mode);
            let gate = self.auth_tree.l1_gate(resolution.mode);
            let mut clear_workflow = || {
                if let Ok(mut workflow) = gate.workflow.try_lock() {
                    workflow.clear();
                }
            };
            crate::features::judge::get_assignments_with_workflow_cleanup(
                &mut runtime,
                include_expired,
                &mut clear_workflow,
            )
            .await
        });
        self.finish_routed(resolution, result)
    }

    /// 通过希冀路线策略读取作业，并返回安全解析计数。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn judge_assignments_diagnostics(
        &self,
        include_expired: bool,
    ) -> RoutedResult<JudgeAssignmentsDiagnostics> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Judge))
            .await?;
        let _l2_guard = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Judge)
            .lock()
            .await;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::judge::get_assignments_diagnostics(
                &mut self.runtime_for(resolution.mode),
                include_expired,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }

    /// 通过希冀路线策略读取一项作业详情。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn judge_assignment(
        &self,
        course_id: &str,
        assignment_id: &str,
    ) -> RoutedResult<JudgeAssignmentDetail> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Judge))
            .await?;
        let fence = self.repository.begin_fence().ok().flatten();
        let _l2_guard = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Judge)
            .lock()
            .await;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::judge::get_assignment_detail(
                &mut self.runtime_for(resolution.mode),
                course_id,
                assignment_id,
            )
            .await
        );
        let routed = self.finish_routed(resolution, result)?;
        self.persist_read_cache(
            fence.as_ref(),
            routed.resolution.mode,
            CacheQuery::JudgeDetail {
                course_id: course_id.to_owned(),
                assignment_id: assignment_id.to_owned(),
            },
            CachePayload::JudgeDetail(Box::new(routed.data.clone())),
            CacheCompleteness::Complete,
        );
        Ok(routed)
    }

    /// 通过一次希冀路线策略决策读取多项作业详情。
    ///
    /// # Errors
    ///
    /// 路线解析、会话校验、上游请求或响应解析失败时返回错误。
    pub async fn judge_assignment_details(
        &self,
        keys: &[JudgeAssignmentKey],
    ) -> RoutedResult<Vec<JudgeAssignmentDetail>> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Judge))
            .await?;
        let _l2_guard = self
            .auth_tree
            .subsystem_gate(crate::auth::tree::SubsystemKind::Judge)
            .lock()
            .await;
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            crate::features::judge::get_assignment_details(
                &mut self.runtime_for(resolution.mode),
                keys,
            )
            .await
        );
        self.finish_routed(resolution, result)
    }
}
