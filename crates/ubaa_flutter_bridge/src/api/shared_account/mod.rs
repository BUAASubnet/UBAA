//! 平台安全索引捕获的撤销版本，不含凭据或学校身份。
use super::{
    agenda::BridgeAgendaStore,
    cache::cache_error,
    client::{BridgeClient, BridgeError, catch_panic, disposed_error},
};
use std::path::Path;
use ubaa_core::facade as core;

pub struct BridgeSharedAccount {
    pub(crate) guard: core::SharedAccountGuard,
}
impl BridgeSharedAccount {
    #[must_use]
    pub fn memory(revision: u64, retain_session: bool) -> Self {
        Self {
            guard: core::SharedAccountGuard::memory(revision)
                .with_session_retention(retain_session),
        }
    }

    #[must_use]
    pub fn duplicate(&self) -> Self {
        Self {
            guard: self.guard.clone(),
        }
    }

    pub fn revoke(&self) {
        self.guard.revoke();
    }

    /// 只绑定固定本机版本，任何后续检查失败后永久失效。
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub fn capture(
        directory: String,
        generation: u64,
        retain_session: bool,
    ) -> Result<Self, BridgeError> {
        Ok(Self {
            guard: ubaa_runtime::capture_account(
                &std::path::PathBuf::from(directory),
                generation,
                retain_session,
            )
            .map_err(|error| BridgeError::from_core(error, None))?,
        })
    }
}
impl BridgeClient {
    /// 为当前账号绑定平台安全存储提供的密钥。两个参数均为空时解除绑定。
    ///
    /// # Errors
    /// 账号与密钥未成对提供、账号为空、密钥长度非法、共享归属失效或客户端已关闭时拒绝。
    pub async fn bind_ibuaa_ticket_key(
        &self,
        account_id: Option<String>,
        key: Option<Vec<u8>>,
    ) -> Result<(), BridgeError> {
        use std::sync::atomic::Ordering::SeqCst;

        let key = key
            .map(|mut key| {
                let bytes = <[u8; 32]>::try_from(key.as_slice());
                key.fill(0);
                bytes.map(core::CacheKey::new)
            })
            .transpose();
        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        let invalid = || cache_error(core::CacheError::InvalidInput);
        let key = key.map_err(|_| invalid())?;
        if account_id.is_some() != key.is_some()
            || account_id.as_ref().is_some_and(|id| id.trim().is_empty())
        {
            return Err(invalid());
        }
        catch_panic(async {
            let client = self.current_client()?;
            client
                .bind_ibuaa_ticket_key(account_id, key)
                .map_err(|error| BridgeError::from_core(error, None))
        })
        .await
    }

    /// 清理当前账号的本机原生票据、会话与密钥绑定。
    ///
    /// # Errors
    /// 共享归属失效、本地清理失败或客户端已关闭时返回稳定错误。
    pub async fn clear_ibuaa_ticket(&self) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            client
                .clear_ibuaa_ticket()
                .map_err(|error| BridgeError::from_core(error, None))
        })
        .await
    }

    /// 仅使用账号密码重建当前账号的 i 北航原生会话，不修改已有 CAS 会话。
    ///
    /// # Errors
    /// 输入无效、客户端已销毁或原生重认证失败时返回稳定错误。
    pub async fn reauthenticate_ibuaa(
        &self,
        username: String,
        password: String,
    ) -> Result<(), BridgeError> {
        use std::sync::atomic::Ordering::SeqCst;

        let password = core::SecretValue::new(password);
        if username.trim().is_empty() || password.expose_secret().is_empty() {
            return Err(BridgeError::local(
                super::client::BridgeErrorCode::InvalidInput,
                super::client::BridgeErrorKind::Input,
                false,
                "用户名和密码不能为空",
            ));
        }
        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .reauthenticate_ibuaa(core::LoginInput {
                    username: username.trim().into(),
                    password,
                })
                .await
                .map_err(|error| BridgeError::from_core(error, None));
            if self.is_disposed.load(SeqCst) {
                return Err(disposed_error());
            }
            result
        })
        .await
    }

    /// 仅在此退出调用内使用条件撤销票据，结束后恢复旧归属，不能继承为普通写资格。
    ///
    /// # Errors
    /// 票据已被另一登录取代、客户端已关闭或本地退出失败时返回稳定错误。
    pub async fn logout_with_shared_account(
        &self,
        scope: &BridgeSharedAccount,
    ) -> Result<(), BridgeError> {
        use futures_util::FutureExt;
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        let guard_for_session = scope.guard.clone();
        tokio::task::spawn_blocking(move || guard_for_session.check())
            .await
            .map_err(|_| super::client::panic_error())?
            .map_err(|error| BridgeError::from_core(error, None))?;
        self.end_local_session();
        self.cancel_bhpan_transfers();
        self.cancel_interactive_login();
        let client = self.current_client()?;
        self.hangzhou_challenges.clear();
        // 更换为匿名撤销票据会解绑缓存，先在该票据下关闭旧库的写回栅栏。
        let cache_result = self.deactivate_revoked_cache(scope).await;
        let result =
            std::panic::AssertUnwindSafe(ubaa_runtime::logout_revoked(&client, &scope.guard))
                .catch_unwind()
                .await;
        client.unbind_repository();
        if let Some(cache) = self
            .local_cache
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .take()
        {
            let _ = cache.close();
        }
        match result {
            Ok(Ok(())) => {
                cache_result.map_err(cache_error)?;
                let guard_after = scope.guard.clone();
                tokio::task::spawn_blocking(move || guard_after.check())
                    .await
                    .map_err(|_| super::client::panic_error())?
                    .map_err(|error| BridgeError::from_core(error, None))
            }
            Ok(Err(error)) => Err(BridgeError::from_core(error, None)),
            Err(_) => Err(super::client::panic_error()),
        }
    }

    /// # Errors
    /// 已关闭或已绑定的客户端拒绝开启候选登录。
    pub fn begin_login_candidate(&self) -> Result<(), BridgeError> {
        self.current_client()?
            .begin_login_candidate()
            .map_err(|error| BridgeError::from_core(error, None))
    }

    /// 绑定本机版本。账号名用于比对原始诊断归属和首次接纳同账号的原生会话。
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub fn bind_shared_account(
        &self,
        scope: &BridgeSharedAccount,
        expected_diagnostics_username: Option<String>,
    ) -> Result<(), BridgeError> {
        let client = self.current_client()?;
        ubaa_runtime::bind_account(&client, &scope.guard, expected_diagnostics_username)
            .map_err(|error| BridgeError::from_core(error, None))?;
        self.hangzhou_challenges.clear();
        Ok(())
    }
}
impl BridgeAgendaStore {
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub async fn open_shared(
        config_dir: String,
        account_id: String,
        scope: &BridgeSharedAccount,
    ) -> Result<Self, super::agenda::models::BridgeAgendaError> {
        let guard = scope.guard.clone();
        tokio::task::spawn_blocking(move || {
            core::AgendaStore::open_shared(Path::new(&config_dir), &account_id, guard)
                .map(|store| Self { store })
                .map_err(super::agenda::convert::error)
        })
        .await
        .map_err(|_| super::agenda::convert::error(core::CacheError::Unavailable))?
    }

    #[must_use]
    pub fn with_shared_account(&self, scope: &BridgeSharedAccount) -> Self {
        Self {
            store: self.store.clone().with_shared_account(scope.guard.clone()),
        }
    }
}
impl BridgeClient {
    async fn deactivate_revoked_cache(&self, scope: &BridgeSharedAccount) -> core::CacheResult<()> {
        let cache = self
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

#[cfg(test)]
mod tests;
