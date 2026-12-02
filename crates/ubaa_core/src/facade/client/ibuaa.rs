//! i 北航票据的宿主绑定与测试传输注入。

use super::UbaaClient;
use crate::{cache::CacheKey, error::Result, facade::SharedAccountGuard};

impl UbaaClient {
    /// 将原生票据绑定到宿主提供的账号和数据密钥。两者齐备时保存当前同账号票据。
    ///
    /// # Errors
    /// 客户端已关闭、当前操作已取消或本机账号归属失效时拒绝绑定。
    pub fn bind_ibuaa_ticket_key(
        &mut self,
        account_id: Option<String>,
        key: Option<CacheKey>,
    ) -> Result<()> {
        self.direct_runtime.ensure_primary_client()?;
        self.direct_runtime.check_authentication_scope()?;
        let _permit = self
            .direct_runtime
            .shared_account
            .as_ref()
            .map(SharedAccountGuard::acquire)
            .transpose()?;
        self.ibuaa.bind_ticket_key(account_id, key);
        Ok(())
    }

    /// 删除本地原生票据并清空原生会话和密钥绑定。
    ///
    /// # Errors
    /// 客户端已关闭或本机账号归属失效时拒绝清理。磁盘删除失败时返回本机存储错误。
    pub fn clear_ibuaa_ticket(&mut self) -> Result<()> {
        self.direct_runtime.ensure_primary_client()?;
        self.direct_runtime.check_authentication_scope()?;
        let _permit = self
            .direct_runtime
            .shared_account
            .as_ref()
            .map(SharedAccountGuard::acquire)
            .transpose()?;
        self.ibuaa.clear_now()
    }

    /// 为确定性测试启用 i 北航，沿用会话存储的配置目录。
    #[cfg(feature = "test-contract")]
    #[doc(hidden)]
    #[must_use]
    pub fn with_ibuaa_transport<T: crate::ports::HttpTransport + 'static>(
        mut self,
        transport: T,
    ) -> Self {
        self.ibuaa = std::sync::Arc::new(crate::auth::ibuaa::IbuaaCoordinator::new(
            std::sync::Arc::new(transport),
            &self.sessions.config_directory(),
        ));
        self
    }
}
