//! SPOC 作业提交入口（`&self` + `CommandExecutor`）。

use std::sync::atomic::{AtomicBool, Ordering};

use crate::cache::CacheInvalidation;
use crate::domain::{
    ReadonlyFeature, SpocSubmitAction, SpocSubmitReceipt, bhpan::transfer::BhpanTransfer,
};
use crate::facade::{RoutedResult, UbaaClient};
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
                Box::pin(async move { submit::submit(rt, &action, &path, &name, transfer).await })
            },
            submit_cache_effect,
        )
        .await
    }
}
