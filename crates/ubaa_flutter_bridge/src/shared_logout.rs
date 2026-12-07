//! 条件注销时先关闭 SQLite 写回栅栏，再临时绑定撤销票据。

use crate::api::{
    client::{BridgeClient, BridgeError},
    shared_account::{BridgeSharedAccount, LogoutRestore},
};
use ubaa_core::facade as core;

impl<'a> LogoutRestore<'a> {
    pub(crate) fn bind(
        client: &'a core::UbaaClient,
        scope: &BridgeSharedAccount,
    ) -> Result<Self, BridgeError> {
        scope
            .guard
            .with_current(|| {
                let previous = client.shared_account_guard();
                client.bind_shared_account(Some(scope.guard.clone()));
                Self { client, previous }
            })
            .map_err(|error| BridgeError::from_core(error, None))
    }
    pub(crate) async fn deactivate_cache(
        bridge: &BridgeClient,
        scope: &BridgeSharedAccount,
    ) -> core::CacheResult<()> {
        let cache = bridge
            .local_cache
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let Some(cache) = cache else { return Ok(()) };
        let cache = cache.with_shared_account(scope.guard.clone());
        match tokio::task::spawn_blocking(move || cache.deactivate())
            .await
            .map_err(|_| core::CacheError::Unavailable)?
        {
            // 并发读取发现撤销后可能已经解绑旧库。绑定撤销票据时仍会核对代次。
            Err(core::CacheError::Superseded) => Ok(()),
            result => result,
        }
    }
}
