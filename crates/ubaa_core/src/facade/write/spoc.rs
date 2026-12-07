//! SPOC 作业提交入口（`&self` + `CommandExecutor`）。

use std::path::Path;

use crate::cache::CacheInvalidation;
use crate::domain::{
    ReadonlyFeature, SpocSubmitAction, SpocSubmitReceipt, bhpan::transfer::BhpanTransfer,
};
use crate::facade::{RoutedResult, SpocPreparedSubmission, UbaaClient};
use crate::features::spoc::submit;
use crate::routing::domains::RouteTarget;

use super::super::command_executor::WriteCommandSpec;

impl UbaaClient {
    /// 重新读取作业资格并将确认摘要绑定到所选文件。
    ///
    /// # Errors
    /// 未认证、文件无效或作业资格检查失败时返回错误。
    pub async fn prepare_spoc_submit_assignment(
        &self,
        action: &SpocSubmitAction,
        path: &Path,
        name: &str,
        transfer: BhpanTransfer,
    ) -> RoutedResult<SpocPreparedSubmission> {
        let resolution = self
            .resolve_write_route(ReadonlyFeature::Spoc, None)
            .await?;
        let mut rt = self.runtime_for(resolution.mode);
        let result = submit::prepare(&mut rt, action, path, name, transfer).await;
        self.finish_routed(resolution, result)
    }

    /// 消费预检结果提交一次，成功后失效对应 SPOC 作业范围。
    ///
    /// # Errors
    /// 路线不匹配、预检材料失效或提交请求失败时返回错误。
    pub async fn confirm_spoc_submit_assignment(
        &self,
        prepared: SpocPreparedSubmission,
    ) -> RoutedResult<SpocSubmitReceipt> {
        let resolution = self
            .resolve_write_route(ReadonlyFeature::Spoc, Some(prepared.route()))
            .await?;
        let assignment_id = prepared.assignment_id().to_owned();
        let mut rt = self.runtime_for(resolution.mode);
        rt.begin_non_idempotent_operation();
        let result = submit::confirm(&mut rt, prepared).await;
        if let Ok(_receipt) = &result
            && let Ok(mutation_seq) = self.repository.invalidate(
                resolution.mode,
                &[CacheInvalidation::Spoc { assignment_id }],
                &[],
                &["spoc"],
            )
        {
            self.events.emit(crate::events::CoreEvent::ResourceUpdated {
                scope_key: None,
                resource: "spoc".to_owned(),
                mutation_seq,
                batch_final: true,
            });
        }
        self.finish_routed_write(resolution, result)
    }

    /// 直接提交 SPOC 作业（无两阶段调用方持有），自动经历 `CommandExecutor` 401 重放与命令级 `WebVPN` 切换。
    ///
    /// # Errors
    /// 未认证、文件预处理失败或提交失败时返回错误。
    pub async fn spoc_submit_assignment(
        &self,
        action: SpocSubmitAction,
        path: std::path::PathBuf,
        name: String,
        transfer: BhpanTransfer,
    ) -> RoutedResult<SpocSubmitReceipt> {
        let assignment_id = action.assignment_id.clone();
        self.execute_command_write(
            WriteCommandSpec {
                target: RouteTarget::Feature(ReadonlyFeature::Spoc),
                subsystem: Some(crate::auth::tree::SubsystemKind::Spoc),
                impacts: vec![CacheInvalidation::Spoc { assignment_id }],
                extra_queries: Vec::new(),
                singleflight_domains: &["spoc"],
                resource_name: "spoc",
            },
            move |rt| {
                let action = action.clone();
                let path = path.clone();
                let name = name.clone();
                let transfer = transfer.clone();
                Box::pin(async move {
                    let prepared = submit::prepare(rt, &action, &path, &name, transfer).await?;
                    rt.begin_non_idempotent_operation();
                    submit::confirm(rt, prepared).await
                })
            },
        )
        .await
    }
}
