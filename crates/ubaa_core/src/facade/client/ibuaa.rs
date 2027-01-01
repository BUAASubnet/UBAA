//! i 北航票据的宿主绑定与测试传输注入。

use std::sync::Arc;

use super::UbaaClient;
use crate::{cache::CacheKey, error::Result, facade::AccountFence};

impl UbaaClient {
    /// 将原生票据绑定到宿主提供的账号和数据密钥。两者齐备时保存当前同账号票据。
    ///
    /// # Errors
    /// 客户端已关闭、当前操作已取消或本机账号归属失效时拒绝绑定。
    pub fn bind_ibuaa_ticket_key(
        &self,
        account_id: Option<String>,
        key: Option<CacheKey>,
    ) -> Result<()> {
        let rt = self.runtime_for(crate::domain::ConnectionMode::Direct);
        rt.check_authentication_scope()?;
        let shared = self.account_fence();
        AccountFence::check_delivery(shared.as_ref())?;
        let retain = shared.as_ref().is_none_or(AccountFence::retains_session);
        self.auth_tree
            .ibuaa
            .bind_ticket_key(account_id, key.filter(|_| retain));
        Ok(())
    }

    /// 声明当前客户端的交互入口（GUI 或 CLI），用于 i 北航设备名区分。
    pub fn set_ibuaa_surface(&self, surface: crate::app_service::Surface) {
        self.auth_tree.ibuaa.set_surface(surface);
    }

    /// 仅使用账号密码重建当前已核实账号的 i 北航原生会话，不修改已有 CAS 会话。
    ///
    /// # Errors
    /// 输入无效、未登录、路线账号不一致、账号代次冲突、操作取消或原生认证失败时返回安全错误。
    pub async fn reauthenticate_ibuaa(&self, input: crate::domain::LoginInput) -> Result<()> {
        let _direct_rt = self.runtime_for(crate::domain::ConnectionMode::Direct);
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        if input.username.trim().is_empty() || input.password.expose_secret().is_empty() {
            return Err(crate::error::UbaaError::invalid_input(
                "用户名和密码不能为空",
            ));
        }
        let route = self.active_routes().into_iter().next().ok_or_else(|| {
            crate::error::UbaaError::authentication_required("当前未登录，请先登录后重试")
        })?;
        let expected = self
            .expected_route_owner()
            .or_else(|| self.runtime_for(route).verified_school_id())
            .ok_or_else(|| {
                crate::error::UbaaError::authentication_required("当前路线身份尚未核实")
            })?;
        Box::pin(self.ensure_route_owner_for(route, &expected)).await?;
        let mut rt = self.runtime_for(route);
        rt.sync_authentication_generation();
        let current_account = rt
            .account_name()
            .ok_or_else(|| crate::error::UbaaError::authentication_required("路线身份尚未确认"))?;
        if [
            self.direct_state.account_name(),
            self.webvpn_state.account_name(),
        ]
        .into_iter()
        .flatten()
        .any(|name| !name.eq_ignore_ascii_case(&current_account))
        {
            return Err(crate::error::UbaaError::authentication_required(
                "路线会话账号不一致，请重新登录",
            )
            .with_auth_reason(crate::error::AuthReason::IdentityMismatch));
        }
        let ibuaa = Arc::clone(&self.auth_tree.ibuaa);
        ibuaa
            .reauthenticate_with_password(&rt, &current_account, &input)
            .await
            .map_err(crate::error::UbaaError::for_facade)
    }

    /// 为确定性测试启用 i 北航，沿用会话存储的配置目录。
    #[cfg(feature = "test-support")]
    #[doc(hidden)]
    #[must_use]
    pub fn with_ibuaa_transport<T: crate::ports::HttpTransport + 'static>(
        mut self,
        transport: T,
    ) -> Self {
        let ibuaa = Arc::new(crate::auth::ibuaa::IbuaaCoordinator::new(
            Arc::new(transport),
            &self.sessions.config_directory(),
        ));
        self.auth_tree = Arc::new(crate::auth::tree::AuthTree::new(
            Arc::clone(&self.events),
            ibuaa,
        ));
        self
    }
}
