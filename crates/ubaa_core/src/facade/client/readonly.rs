//! 并发业务读取实例与业务会话材料提交入口（全部 `&self` 并发安全）。
use super::UbaaClient;
use crate::domain::ConnectionMode;
use crate::session::business_cache::Invalidation;
use std::sync::{Arc, RwLock};

impl UbaaClient {
    pub(in crate::facade) fn clone_shared_handle(&self) -> Self {
        Self {
            raw_diagnostics: self.raw_diagnostics.clone(),
            events: Arc::clone(&self.events),
            transport_hub: Arc::clone(&self.transport_hub),
            routing: Arc::clone(&self.routing),
            auth_tree: Arc::clone(&self.auth_tree),
            repository: Arc::clone(&self.repository),
            network: self.network,
            config_dir: self.config_dir.clone(),
            route_generation: Arc::clone(&self.route_generation),
            direct_state: Arc::clone(&self.direct_state),
            webvpn_state: Arc::clone(&self.webvpn_state),
            sessions: self.sessions.clone(),
            session_conflict_seen: Arc::clone(&self.session_conflict_seen),
            business_sessions: Arc::clone(&self.business_sessions),
            interactive: Arc::clone(&self.interactive),
            mail: Arc::clone(&self.mail),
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
            consumer_closed: self.consumer_closed.clone(),
        }
    }

    pub(crate) fn persist_business_session(&self, route: ConnectionMode) {
        self.runtime_for(route).persist_business_session();
    }

    /// 清除当前实例持有的业务会话缓存。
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
