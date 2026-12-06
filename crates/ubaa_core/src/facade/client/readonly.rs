//! 并发业务读取实例与业务会话材料提交入口（全部 `&self` 并发安全）。
use super::UbaaClient;
use crate::domain::ConnectionMode;
use crate::error::Result;
use crate::session::business_cache::Invalidation;
use std::sync::{Arc, RwLock};

impl UbaaClient {
    /// 在新的架构下，`UbaaClient` 全程支持 `&self` 并发调用；保留派生兼容入口。
    ///
    /// # Errors
    /// 主客户端会话已失效时拒绝派生。
    pub fn fork_parallel_readonly(&self) -> Result<Self> {
        if self.is_readonly_fork {
            return Err(crate::error::UbaaError::invalid_input(
                "只读派生实例不能再次派生",
            ));
        }
        self.guard_latest_session_ownership()?;
        let mut cloned = self.clone_shared_handle();
        cloned.is_readonly_fork = true;
        cloned.forked_state_gens = Some((
            self.direct_state.authentication_generation(),
            self.webvpn_state.authentication_generation(),
            self.direct_state.feature_state.lifecycle_generation(),
            self.webvpn_state.feature_state.lifecycle_generation(),
        ));
        Ok(cloned)
    }

    /// 同步修订检查。
    ///
    /// # Errors
    /// 外部会话替换或存储故障保持原错误分类。
    pub fn synchronize_parallel_readonly(&self, parent: &Self) -> Result<bool> {
        parent.guard_latest_session_ownership()?;
        if let Some((d_auth, w_auth, d_life, w_life)) = self.forked_state_gens
            && (d_auth != parent.direct_state.authentication_generation()
                || w_auth != parent.webvpn_state.authentication_generation()
                || d_life != parent.direct_state.feature_state.lifecycle_generation()
                || w_life != parent.webvpn_state.feature_state.lifecycle_generation())
        {
            return Ok(false);
        }
        self.guard_latest_session_ownership()?;
        Ok(Arc::ptr_eq(&self.direct_state, &parent.direct_state)
            && Arc::ptr_eq(&self.webvpn_state, &parent.webvpn_state))
    }

    /// 派生独立并发通道客户端（v2 下直接共享底层 `&self` 引擎）。
    #[doc(hidden)]
    pub fn fork_primary_lane(&self) -> Result<Self> {
        self.guard_latest_session_ownership()?;
        let mut cloned = self.clone_shared_handle();
        cloned.forked_direct_auth_gen = Some(self.direct_state.authentication_generation());
        Ok(cloned)
    }

    #[doc(hidden)]
    pub fn synchronize_primary_lane(&self, parent: &Self) -> Result<bool> {
        parent.guard_latest_session_ownership()?;
        if !Arc::ptr_eq(&self.direct_state, &parent.direct_state)
            || self
                .forked_direct_auth_gen
                .is_some_and(|auth_gen| auth_gen != parent.direct_state.authentication_generation())
        {
            return Ok(false);
        }
        self.guard_latest_session_ownership()?;
        Ok(true)
    }

    fn clone_shared_handle(&self) -> Self {
        Self {
            raw_diagnostics: self.raw_diagnostics.clone(),
            events: Arc::clone(&self.events),
            transport_hub: Arc::clone(&self.transport_hub),
            routing: Arc::clone(&self.routing),
            auth_tree: Arc::clone(&self.auth_tree),
            repository: Arc::clone(&self.repository),
            network: self.network.clone(),
            read_recovery_batch: self.read_recovery_batch.clone(),
            domain_routes: Arc::clone(&self.domain_routes),
            config_dir: self.config_dir.clone(),
            route_pin: RwLock::new(
                *self
                    .route_pin
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner),
            ),
            route_generation: Arc::clone(&self.route_generation),
            config: RwLock::new(
                self.config
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .clone(),
            ),
            probe: Arc::clone(&self.probe),
            direct_state: Arc::clone(&self.direct_state),
            webvpn_state: Arc::clone(&self.webvpn_state),
            sessions: self.sessions.clone(),
            session_conflict_seen: Arc::clone(&self.session_conflict_seen),
            business_sessions: Arc::clone(&self.business_sessions),
            interactive: Arc::clone(&self.interactive),
            bhpan: Arc::clone(&self.bhpan),
            bhpan_token: self.bhpan_token.clone(),
            cloud_print: Arc::clone(&self.cloud_print),
            verified_login: RwLock::new(
                self.verified_login
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner)
                    .clone(),
            ),
            verified_login_generations: RwLock::new(
                *self
                    .verified_login_generations
                    .read()
                    .unwrap_or_else(std::sync::PoisonError::into_inner),
            ),
            consumer_closed: Arc::clone(&self.consumer_closed),
            is_readonly_fork: self.is_readonly_fork,
            forked_direct_auth_gen: self.forked_direct_auth_gen,
            forked_state_gens: self.forked_state_gens,
        }
    }

    /// 尝试保存实际路线只读 worker 在成功读取后更新的业务会话材料。
    pub fn persist_business_session(&self, route: ConnectionMode) {
        self.runtime_for(route).persist_business_session();
    }

    /// 清除主客户端共享的两条路线业务会话缓存。
    pub fn clear_business_session_cache(&self) {
        if self
            .business_sessions
            .invalidate(Invalidation::RevokeAll)
            .is_err()
        {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
    }
}
