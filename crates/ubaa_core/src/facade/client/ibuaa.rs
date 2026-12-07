//! i 北航票据的宿主绑定与测试传输注入。

use std::sync::Arc;

use super::UbaaClient;
use crate::{cache::CacheKey, error::Result, facade::SharedAccountGuard};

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
        rt.ensure_primary_client()?;
        rt.check_authentication_scope()?;
        let shared = self.shared_account_guard();
        let _permit = shared
            .as_ref()
            .map(SharedAccountGuard::acquire)
            .transpose()?;
        let retain = shared
            .as_ref()
            .is_none_or(SharedAccountGuard::retains_session);
        self.auth_tree
            .ibuaa
            .bind_ticket_key(account_id, key.filter(|_| retain));
        Ok(())
    }

    /// 删除本地原生票据并清空原生会话和密钥绑定。
    ///
    /// # Errors
    /// 客户端已关闭或本机账号归属失效时拒绝清理。磁盘删除失败时返回本机存储错误。
    pub fn clear_ibuaa_ticket(&self) -> Result<()> {
        let rt = self.runtime_for(crate::domain::ConnectionMode::Direct);
        rt.ensure_primary_client()?;
        rt.check_authentication_scope()?;
        let shared = self.shared_account_guard();
        let _permit = shared
            .as_ref()
            .map(SharedAccountGuard::acquire)
            .transpose()?;
        self.auth_tree.ibuaa.clear_now()
    }

    /// 仅使用账号密码重建当前已核实账号的 i 北航原生会话，不修改已有 CAS 会话。
    ///
    /// # Errors
    /// 输入无效、未登录、路线账号不一致、共享账号代次冲突、操作取消或原生认证失败时返回安全错误。
    pub async fn reauthenticate_ibuaa(&self, input: crate::domain::LoginInput) -> Result<()> {
        let direct_rt = self.runtime_for(crate::domain::ConnectionMode::Direct);
        direct_rt.ensure_primary_client()?;
        self.guard_latest_session_ownership()?;
        self.check_school_requests()?;
        if input.username.trim().is_empty() || input.password.expose_secret().is_empty() {
            return Err(crate::error::UbaaError::invalid_input(
                "用户名和密码不能为空",
            ));
        }
        let (route, current_account) = match (
            self.direct_state.account_name(),
            self.webvpn_state.account_name(),
        ) {
            (None, None) => {
                let fallback_route = if self.direct_state.has_local_session() {
                    Some(crate::domain::ConnectionMode::Direct)
                } else if self.webvpn_state.has_local_session() {
                    Some(crate::domain::ConnectionMode::WebVpn)
                } else {
                    None
                };
                match (fallback_route, self.auth_tree.known_username()) {
                    (Some(route), Some(account)) => (route, account),
                    _ => {
                        return Err(crate::error::UbaaError::authentication_required(
                            "当前未登录，请先登录后重试",
                        ));
                    }
                }
            }
            (Some(direct), Some(webvpn)) if !direct.eq_ignore_ascii_case(&webvpn) => {
                return Err(crate::error::UbaaError::authentication_required(
                    "路线会话账号不一致，请重新登录",
                )
                .with_auth_reason(crate::error::AuthReason::IdentityMismatch));
            }
            (Some(account), _) => (crate::domain::ConnectionMode::Direct, account),
            (None, Some(account)) => (crate::domain::ConnectionMode::WebVpn, account),
        };
        let rt = self.runtime_for(route);
        let ibuaa = Arc::clone(&self.auth_tree.ibuaa);
        ibuaa
            .reauthenticate_with_password(&rt, &current_account, &input)
            .await
            .map_err(crate::error::UbaaError::for_facade)
    }

    /// 为确定性测试启用 i 北航，沿用会话存储的配置目录。
    #[cfg(feature = "test-contract")]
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
