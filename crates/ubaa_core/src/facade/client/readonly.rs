//! 并发业务读取实例与业务会话材料提交入口（全部 `&self` 并发安全）。
use super::UbaaClient;
use crate::domain::ConnectionMode;
use crate::error::Result;
use crate::session::business_cache::Invalidation;
use std::sync::{Arc, RwLock};

impl UbaaClient {
    /// 派生复用当前账号、持有独立路线会话与业务工作态的只读实例。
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
        let hub = Arc::new(crate::transport::TransportHub::from_transports(
            self.transport_hub.http_for(ConnectionMode::Direct).clone(),
            self.transport_hub.http_for(ConnectionMode::WebVpn).clone(),
            self.transport_hub.ibuaa_http().clone(),
        ));
        let (direct_state, webvpn_state) = crate::runtime::session_state::RouteSessionState::pair(
            self.direct_state.fork_readonly(hub.clone())?,
            self.webvpn_state.fork_readonly(hub.clone())?,
        );
        cloned.direct_state = direct_state;
        cloned.webvpn_state = webvpn_state;
        cloned.transport_hub = hub;
        cloned.auth_tree = Arc::new(crate::auth::tree::AuthTree::new(
            self.events.clone(),
            self.auth_tree.ibuaa.clone(),
        ));
        cloned
            .auth_tree
            .remember_username(self.known_account_username().as_deref());
        cloned.is_readonly_fork = true;
        cloned.direct_state.hydrate_verified_business_sessions();
        cloned.webvpn_state.hydrate_verified_business_sessions();
        cloned.guard_latest_session_ownership()?;
        Ok(cloned)
    }

    /// 同步修订检查。
    ///
    /// # Errors
    /// 外部会话替换或存储故障保持原错误分类。
    pub fn synchronize_parallel_readonly(&self, parent: &Self) -> Result<bool> {
        parent.guard_latest_session_ownership()?;
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let child = self.state_for(route);
            let current = parent.state_for(route);
            let Some(owner) = &child.readonly_parent else {
                return Ok(false);
            };
            if !owner.is_current()
                || !std::sync::Weak::ptr_eq(&owner.state, &Arc::downgrade(current))
                || child.current_session_revision() != current.current_session_revision()
            {
                return Ok(false);
            }
        }
        self.guard_latest_session_ownership()?;
        Ok(true)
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

    pub(in crate::facade) fn clone_shared_handle(&self) -> Self {
        Self {
            raw_diagnostics: self.raw_diagnostics.clone(),
            events: Arc::clone(&self.events),
            transport_hub: Arc::clone(&self.transport_hub),
            routing: Arc::clone(&self.routing),
            auth_tree: Arc::clone(&self.auth_tree),
            repository: Arc::clone(&self.repository),
            network: self.network.clone(),
            read_recovery_batch: self.read_recovery_batch.clone(),
            config_dir: self.config_dir.clone(),
            route_generation: Arc::clone(&self.route_generation),
            direct_state: Arc::clone(&self.direct_state),
            webvpn_state: Arc::clone(&self.webvpn_state),
            sessions: self.sessions.clone(),
            session_conflict_seen: Arc::clone(&self.session_conflict_seen),
            business_sessions: Arc::clone(&self.business_sessions),
            interactive: Arc::clone(&self.interactive),
            bhpan: Arc::clone(&self.bhpan),
            bhpan_token: self.bhpan_token.clone(),
            cloud_print: Arc::clone(&self.cloud_print),
            cloud_print_login: Arc::clone(&self.cloud_print_login),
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
        }
    }

    /// 尝试保存实际路线只读 worker 在成功读取后更新的业务会话材料。
    pub fn persist_business_session(&self, route: ConnectionMode) {
        self.runtime_for(route).persist_business_session();
    }

    /// 清除当前实例持有的业务会话缓存。
    pub fn clear_business_session_cache(&self) {
        if self.is_readonly_fork {
            for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                self.state_for(route).clear_business_working_state();
            }
            return;
        }
        if self
            .business_sessions
            .invalidate(Invalidation::RevokeAll)
            .is_err()
        {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
    }
}
