//! 宿主在共享读取/独占认证边界内使用的业务读取实例。
use super::UbaaClient;
use crate::auth::AuthWorkflow;
use crate::error::Result;
use crate::session::business_cache::Invalidation;
use std::sync::Arc;

impl UbaaClient {
    /// 派生只读实例；调用方须让主会话变更和其他学校写入独占客户端。
    ///
    /// 签到扫码准备及提交可以与只读实例并行。只读实例复用连接池、绑定主路线代次，
    /// 并独立维护业务状态。只读实例拒绝登录凭据与学校写入。
    ///
    /// # Errors
    /// 主客户端会话已失效时拒绝派生。
    pub fn fork_parallel_readonly(&mut self) -> Result<Self> {
        self.direct_runtime.ensure_primary_client()?;
        self.guard_latest_session_ownership()?;
        Ok(Self {
            instance_id: super::client::next_client_instance_id(),
            parent_instance_id: self.instance_id,
            raw_diagnostics: self.raw_diagnostics.clone(),
            network: self.network.clone(),
            read_recovery_batch: self.read_recovery_batch.clone(),
            domain_routes: Arc::clone(&self.domain_routes),
            verified_login: None,
            verified_login_generations: None,
            config_dir: None,
            config: self.config.clone(),
            route_generation: self.route_generation,
            probe: Arc::clone(&self.probe),
            direct_runtime: self.direct_runtime.fork_parallel_readonly(),
            webvpn_runtime: self.webvpn_runtime.fork_parallel_readonly(),
            ibuaa: std::sync::Arc::default(),
            direct_auth: AuthWorkflow::default(),
            webvpn_auth: AuthWorkflow::default(),
            sessions: self.sessions.clone(),
            session_conflict_seen: false,
            business_sessions: Arc::clone(&self.business_sessions),
            interactive: super::interactive_auth::state::InteractiveAuthState::default(),
            bhpan: Box::default(),
            bhpan_token: super::bhpan::state::SharedBhpanToken::default(),
            cloud_print: None,
        })
    }

    /// 在下一批开始前同步主客户端修订；账号、路线或实例变化返回 false。
    ///
    /// # Errors
    /// 外部会话替换或存储故障保持原错误分类。
    pub fn synchronize_parallel_readonly(&mut self, parent: &mut Self) -> Result<bool> {
        parent.guard_latest_session_ownership()?;
        Ok(self.parent_instance_id == parent.instance_id
            && self.route_generation == parent.route_generation
            && self
                .direct_runtime
                .synchronize_readonly(&parent.direct_runtime)
            && self
                .webvpn_runtime
                .synchronize_readonly(&parent.webvpn_runtime))
    }

    /// 派生独立并发通道客户端（用于网盘/云打印/日程同步），避免长时间 I/O 持有全局读池屏障。
    #[doc(hidden)]
    pub fn fork_primary_lane(&mut self) -> Result<Self> {
        self.direct_runtime.ensure_primary_client()?;
        self.guard_latest_session_ownership()?;
        Ok(Self {
            instance_id: super::client::next_client_instance_id(),
            parent_instance_id: self.instance_id,
            raw_diagnostics: self.raw_diagnostics.clone(),
            network: self.network.clone(),
            read_recovery_batch: self.read_recovery_batch.clone(),
            domain_routes: Arc::clone(&self.domain_routes),
            verified_login: None,
            verified_login_generations: None,
            config_dir: None,
            config: self.config.clone(),
            route_generation: self.route_generation,
            probe: Arc::clone(&self.probe),
            direct_runtime: self.direct_runtime.fork_primary_lane(),
            webvpn_runtime: self.webvpn_runtime.fork_primary_lane(),
            ibuaa: Arc::clone(&self.ibuaa),
            direct_auth: AuthWorkflow::default(),
            webvpn_auth: AuthWorkflow::default(),
            sessions: self.sessions.clone(),
            session_conflict_seen: false,
            business_sessions: Arc::clone(&self.business_sessions),
            interactive: super::interactive_auth::state::InteractiveAuthState::default(),
            bhpan: Box::default(),
            bhpan_token: self.bhpan_token.clone(),
            cloud_print: None,
        })
    }

    /// 在通道操作开始前同步主客户端修订；实例、路线或认证代次变化返回 false。
    #[doc(hidden)]
    pub fn synchronize_primary_lane(&mut self, parent: &mut Self) -> Result<bool> {
        parent.guard_latest_session_ownership()?;
        Ok(self.parent_instance_id == parent.instance_id
            && self.route_generation == parent.route_generation
            && self
                .direct_runtime
                .synchronize_primary_lane(&parent.direct_runtime)
            && self
                .webvpn_runtime
                .synchronize_primary_lane(&parent.webvpn_runtime))
    }

    /// 尝试保存实际路线只读 worker 在成功读取后更新的业务会话材料。
    pub fn persist_business_session(&mut self, route: crate::domain::ConnectionMode) {
        self.runtime_for(route).persist_business_session();
    }

    /// 清除主客户端共享的两条路线业务会话缓存。
    pub fn clear_business_session_cache(&self) {
        if self.direct_runtime.ensure_primary_client().is_ok()
            && self
                .business_sessions
                .invalidate(Invalidation::RevokeAll)
                .is_err()
        {
            tracing::warn!("全量撤销业务会话缓存失败");
        }
    }
}
