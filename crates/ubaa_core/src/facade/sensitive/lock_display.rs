//! 门锁页面的固定路线与同步撤销；不缓存返回材料。
use super::super::UbaaClient;
use super::super::types::Operation;
use crate::domain::{CgyyLockDisplay, ConnectionMode, ReadonlyFeature};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::RouteFeatureState;
use std::fmt;
use std::sync::{Arc, Weak};
use tokio::sync::watch;

#[derive(Clone)]
pub struct CgyyLockDisplayLease {
    owner: Weak<RouteFeatureState>,
    generation: u64,
    route_generation: u64,
    route: ConnectionMode,
    cancelled: watch::Sender<bool>,
}
impl fmt::Debug for CgyyLockDisplayLease {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("CgyyLockDisplayLease")
    }
}
impl CgyyLockDisplayLease {
    /// 页面隐藏或销毁时同步撤销，不等待网络。
    pub fn cancel(&self) {
        self.cancelled.send_replace(true);
    }
    #[must_use]
    pub fn is_active(&self) -> bool {
        !*self.cancelled.borrow()
    }

    /// 等待页面撤销，供调用者在排队或执行读取时结束等待。
    pub async fn interrupted(&self) -> UbaaError {
        let mut cancelled = self.cancelled.subscribe();
        let _ = cancelled.wait_for(|value| *value).await;
        inactive_lock_display()
    }
}

fn inactive_lock_display() -> UbaaError {
    UbaaError::new(
        ErrorCode::InvalidInput,
        ErrorKind::Input,
        false,
        "门锁页面已失效，请重新打开",
    )
}

impl UbaaClient {
    /// 创建只在当前会话、客户端与路线策略内有效的门锁页面。
    /// # Errors
    /// 没有有效会话或路线不可用时拒绝。
    pub fn open_cgyy_lock_display(&self) -> Result<CgyyLockDisplayLease> {
        let resolution = self
            .resolve_operation_sync(Operation::Feature(ReadonlyFeature::Cgyy))
            .map_err(|e| e.error)?;
        Ok(self.build_cgyy_lock_display(resolution.mode))
    }

    /// 创建只在当前会话、客户端与路线策略内有效的门锁页面（异步非阻塞路由探测）。
    /// # Errors
    /// 没有有效会话或路线不可用时拒绝。
    pub async fn open_cgyy_lock_display_async(&self) -> Result<CgyyLockDisplayLease> {
        let resolution = self
            .resolve_operation(Operation::Feature(ReadonlyFeature::Cgyy))
            .await
            .map_err(|e| e.error)?;
        Ok(self.build_cgyy_lock_display(resolution.mode))
    }

    fn build_cgyy_lock_display(&self, route: ConnectionMode) -> CgyyLockDisplayLease {
        let owner = self.runtime_for(route).feature_state();
        CgyyLockDisplayLease {
            generation: owner.lifecycle_generation(),
            owner: Arc::downgrade(&owner),
            route_generation: self
                .route_generation
                .load(std::sync::atomic::Ordering::Acquire),
            route,
            cancelled: watch::Sender::new(false),
        }
    }
    fn validate_lock_display(&self, lease: &CgyyLockDisplayLease) -> Result<()> {
        self.guard_latest_session_ownership()?;
        self.guard_caller_pinned_route(lease.route)?;
        let owner = self.runtime_for(lease.route).feature_state();
        if !lease.is_active()
            || !Weak::ptr_eq(&lease.owner, &Arc::downgrade(&owner))
            || lease.generation != owner.lifecycle_generation()
            || lease.route_generation
                != self
                    .route_generation
                    .load(std::sync::atomic::Ordering::Acquire)
        {
            return Err(inactive_lock_display());
        }
        Ok(())
    }
    /// 在页面已解析的路线fresh读取，取消后的迟到结果不返回宿主。
    /// # Errors
    /// 会话、页面失效或上游读取失败时返回安全错误。
    pub async fn read_cgyy_lock_display(
        &self,
        lease: &CgyyLockDisplayLease,
    ) -> Result<CgyyLockDisplay> {
        if !self.state_for(lease.route).has_local_session()
            && self.guard_latest_session_ownership().is_ok()
        {
            let observed_gen = self.auth_tree.l1_gate(lease.route).current_gen();
            let _ = tokio::select! {
                biased;
                error = lease.interrupted() => return Err(error),
                ok = Box::pin(self.try_l1_reauth_for_read(lease.route, observed_gen)) => ok,
            };
        }
        self.validate_lock_display(lease)?;
        Box::pin(self.ensure_route_owner(lease.route)).await?;
        let observed_gen = self.auth_tree.l1_gate(lease.route).current_gen();
        let mut rt = self.runtime_for(lease.route);
        let first = tokio::select! {
            biased;
            error = lease.interrupted() => return Err(error),
            result = crate::features::cgyy::lock_display::read(&mut rt) => result,
        };
        let result = if first.as_ref().is_err_and(|error| {
            error.code == crate::error::ErrorCode::AuthenticationRequired
                && !error.is_business_authentication()
        }) && self.guard_latest_session_ownership().is_ok()
            && tokio::select! {
                biased;
                error = lease.interrupted() => return Err(error),
                ok = Box::pin(self.try_l1_reauth_for_read(lease.route, observed_gen)) => ok,
            } {
            rt.sync_authentication_generation();
            tokio::select! {
                biased;
                error = lease.interrupted() => return Err(error),
                result = crate::features::cgyy::lock_display::read(&mut rt) => result,
            }
        } else {
            first
        };
        self.validate_lock_display(lease)?;
        self.finish_caller_pinned(lease.route, result)
            .map(|r| r.data)
    }
}
