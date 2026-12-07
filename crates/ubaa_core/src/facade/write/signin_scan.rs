//! 单次扫码准备材料（协议必需柄之一），仅在 Core 内存中保留；全部 `&self` 并发不阻塞全局读取。
use std::sync::atomic::Ordering;

use super::super::types::Operation;
use super::super::{
    RouteResolution, Routed, RoutedError, RoutedResult, SharedAccountGuard, UbaaClient,
};
use crate::cache::CacheInvalidation;
use crate::{domain::ReadonlyFeature, error::UbaaError, features::signin};

/// 绑定准备时账号、认证代次及路线的单次扫码材料。丢弃即释放。
pub struct PreparedSigninScan {
    material: signin::PreparedScan,
    resolution: RouteResolution,
    route_generation: u64,
    authentication_generation: uuid::Uuid,
    account: Option<SharedAccountGuard>,
}

impl std::fmt::Debug for PreparedSigninScan {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PreparedSigninScan").finish_non_exhaustive()
    }
}

impl UbaaClient {
    /// 打开扫码界面前完成原生授权、业务登录和签名材料准备（不阻塞全局只读请求）。
    ///
    /// # Errors
    /// 路线不可用、未认证或原生签名材料获取失败时返回错误。
    pub async fn prepare_signin_scan(&self) -> RoutedResult<PreparedSigninScan> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Signin))
            .await?;
        let ibuaa = std::sync::Arc::clone(&self.auth_tree.ibuaa);
        let (resolution, result) = crate::facade::routing::read_with_fallback!(
            self,
            resolution,
            signin::prepare_scan_signin(&mut self.runtime_for(resolution.mode), &ibuaa).await
        );
        let authentication_generation = self.state_for(resolution.mode).authentication_generation();
        let material = self.finish_routed(resolution, result)?.data;
        let prepared = PreparedSigninScan {
            material,
            resolution,
            authentication_generation,
            route_generation: self.route_generation.load(Ordering::Acquire),
            account: self.shared_account_guard(),
        };
        Ok(Routed {
            data: prepared,
            resolution,
        })
    }

    /// 消费本次准备材料，按原账号与路线提交一次；成功后推进 `SigninToday` 失效水位。
    ///
    /// # Errors
    /// 准备材料已过期、账号/路线变更、二维码无效或签到提交失败时返回错误。
    pub async fn commit_signin_scan(
        &self,
        prepared: PreparedSigninScan,
        qr_content: &str,
    ) -> RoutedResult<crate::domain::SigninActionResult> {
        let resolution = prepared.resolution;
        let invalid = || RoutedError {
            error: UbaaError::invalid_input("扫码准备已失效，请重新打开扫码"),
            resolution: Some(resolution),
        };
        let same_account = match (&prepared.account, &self.shared_account_guard()) {
            (None, None) => true,
            (Some(old), Some(current)) => old.same_scope(current),
            _ => false,
        };
        if self.route_generation.load(Ordering::Acquire) != prepared.route_generation
            || !same_account
        {
            return Err(invalid());
        }
        self.resolve_write_route(ReadonlyFeature::Signin, Some(resolution.mode))
            .await?;
        let qr = Self::parse_signin_scan_qr(qr_content).map_err(|error| RoutedError {
            error,
            resolution: Some(resolution),
        })?;
        self.execute_prepared_write(resolution, async move |runtime| {
            if runtime.authentication_generation() != prepared.authentication_generation {
                return Err(invalid().error);
            }
            let result = signin::commit_scan_signin(runtime, prepared.material, &qr).await;
            if result.is_ok()
                && let Ok(mutation_seq) = self.repository.invalidate(
                    resolution.mode,
                    &[CacheInvalidation::signin_today()],
                    &[],
                    &["signin"],
                )
            {
                self.events.emit(crate::events::CoreEvent::ResourceUpdated {
                    scope_key: None,
                    resource: "signin".to_owned(),
                    mutation_seq,
                    batch_final: true,
                });
            }
            result
        })
        .await
    }
}
