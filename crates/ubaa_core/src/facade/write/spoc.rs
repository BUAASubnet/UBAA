//! SPOC 作业提交入口（`&self` + `CommandExecutor`）。

use std::path::Path;
use std::sync::atomic::{AtomicBool, Ordering};

use crate::facade::routing::read_with_fallback;

use crate::cache::CacheInvalidation;
use crate::domain::{
    ReadonlyFeature, SpocSubmitAction, SpocSubmitReceipt, bhpan::transfer::BhpanTransfer,
};
use crate::facade::{RoutedResult, SpocPreparedSubmission, UbaaClient};
use crate::features::spoc::submit;
use crate::routing::domains::RouteTarget;

use super::super::command_executor::{WriteCacheEffect, WriteCommandSpec};

fn submit_spec(assignment_id: String) -> WriteCommandSpec<'static> {
    WriteCommandSpec {
        target: RouteTarget::Feature(ReadonlyFeature::Spoc),
        subsystem: Some(crate::auth::tree::SubsystemKind::Spoc),
        impacts: vec![CacheInvalidation::Spoc { assignment_id }],
        extra_queries: Vec::new(),
        singleflight_domains: &["spoc"],
        resource_name: "spoc",
    }
}

fn submit_cache_effect(
    result: &crate::error::Result<SpocSubmitReceipt>,
    sent: bool,
) -> WriteCacheEffect {
    match result {
        Ok(_) => WriteCacheEffect::Invalidate,
        Err(error) if sent && error.code == crate::error::ErrorCode::OutcomeUnknown => {
            WriteCacheEffect::Reconcile
        }
        Err(_) => WriteCacheEffect::Preserve,
    }
}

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
        let mut attempted = false;
        let (resolution, result) = read_with_fallback!(self, resolution, {
            if std::mem::replace(&mut attempted, true) {
                transfer.reset_for_fallback();
            }
            let mut rt = self.runtime_for(resolution.mode);
            submit::prepare(&mut rt, action, path, name, transfer.clone()).await
        });
        self.finish_routed(resolution, result)
    }

    /// 消费预检结果提交一次，成功或结果未知时失效作业列表和目标详情。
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
        let spec = submit_spec(prepared.assignment_id().to_owned());
        self.execute_prepared_write(resolution, async move |rt| {
            let result = submit::confirm(rt, prepared).await;
            let effect = submit_cache_effect(&result, rt.has_sent_write());
            self.apply_write_cache_effect(resolution.mode, &spec, effect);
            result
        })
        .await
    }

    /// 直接提交 SPOC 作业。仅在写入前允许重认证和切换路线。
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
        let attempted = AtomicBool::new(false);
        self.execute_command_write_classified(
            submit_spec(action.assignment_id.clone()),
            None,
            move |rt| {
                let action = action.clone();
                let path = path.clone();
                let name = name.clone();
                if attempted.swap(true, Ordering::AcqRel) {
                    transfer.reset_for_fallback();
                }
                let transfer = transfer.clone();
                Box::pin(async move {
                    let prepared = submit::prepare(rt, &action, &path, &name, transfer).await?;
                    rt.begin_non_idempotent_operation();
                    submit::confirm(rt, prepared).await
                })
            },
            submit_cache_effect,
        )
        .await
    }
}
