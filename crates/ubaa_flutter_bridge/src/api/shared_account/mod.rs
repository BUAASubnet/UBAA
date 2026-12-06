//! 平台安全索引捕获的撤销版本，不含凭据或学校身份。
use super::{
    agenda::BridgeAgendaStore,
    client::{BridgeClient, BridgeError, catch_panic, disposed_error},
    offline::BridgeOfflineCache,
};
use std::path::Path;
use ubaa_core::facade as core;

pub(crate) struct LogoutRestore<'a> {
    pub(crate) client: &'a mut core::UbaaClient,
    pub(crate) previous: Option<core::SharedAccountGuard>,
}
impl Drop for LogoutRestore<'_> {
    fn drop(&mut self) {
        self.client.bind_shared_account(self.previous.take());
    }
}

pub struct BridgeSharedAccount {
    pub(crate) guard: core::SharedAccountGuard,
}
impl BridgeSharedAccount {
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
            guard: core::SharedAccountGuard::new(&std::path::PathBuf::from(directory), generation)
                .map_err(|error| BridgeError::from_core(error, None))?
                .with_session_retention(retain_session),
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
        let invalid = || super::offline::cache_error(core::CacheError::InvalidInput);
        let key = key.map_err(|_| invalid())?;
        if account_id.is_some() != key.is_some()
            || account_id.as_ref().is_some_and(|id| id.trim().is_empty())
        {
            return Err(invalid());
        }
        catch_panic(async {
            let mut inner = self.inner.lock().await;
            if self.is_disposed.load(SeqCst) {
                return Err(disposed_error());
            }
            inner
                .as_mut()
                .ok_or_else(disposed_error)?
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
        use std::sync::atomic::Ordering::SeqCst;

        if self.is_disposed.load(SeqCst) {
            return Err(disposed_error());
        }
        catch_panic(async {
            let mut inner = self.inner.lock().await;
            if self.is_disposed.load(SeqCst) {
                return Err(disposed_error());
            }
            inner
                .as_mut()
                .ok_or_else(disposed_error)?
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
        catch_panic(async {
            let mut guard = self.inner.lock_primary_shared().await;
            if self.is_disposed.load(SeqCst) {
                return Err(disposed_error());
            }
            let result = guard
                .as_mut()
                .ok_or_else(disposed_error)?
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
        let mut inner = self.inner.lock().await;
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        // 等待客户端期间，共享归属可能已换到另一个账号。
        let guard_for_logout = scope.guard.clone();
        tokio::task::spawn_blocking(move || guard_for_logout.check())
            .await
            .map_err(|_| super::client::panic_error())?
            .map_err(|error| BridgeError::from_core(error, None))?;
        self.inner.clear_readers().await;
        self.hangzhou_challenges.clear();
        self.write_intents.lock().await.clear();
        let client = inner.as_mut().ok_or_else(super::client::disposed_error)?;
        let previous = client.shared_account_guard();
        client.bind_shared_account(Some(scope.guard.clone()));
        let restore = LogoutRestore { client, previous };
        let result = std::panic::AssertUnwindSafe(restore.client.logout())
            .catch_unwind()
            .await;
        match result {
            Ok(result) => result.map_err(|error| BridgeError::from_core(error, None)),
            Err(_) => Err(super::client::panic_error()),
        }
    }

    /// 为显式登录解除本进程的共享归属，清理旧写意图与派生读取。
    ///
    /// # Errors
    /// 客户端已关闭或更新门控生效时返回稳定错误。
    pub async fn release_shared_account_for_login(&self) -> Result<(), BridgeError> {
        self.release_shared_account(None).await
    }

    /// 凭当前撤销票据删除旧账号的本机原生票据，再解除共享归属。
    ///
    /// # Errors
    /// 撤销票据过时、客户端已关闭或本机清理失败时返回稳定错误。
    pub async fn release_revoked_shared_account_for_login(
        &self,
        scope: &BridgeSharedAccount,
    ) -> Result<(), BridgeError> {
        self.release_shared_account(Some(scope)).await
    }

    async fn release_shared_account(
        &self,
        scope: Option<&BridgeSharedAccount>,
    ) -> Result<(), BridgeError> {
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        let mut inner = self.inner.lock().await;
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        let client = inner.as_mut().ok_or_else(super::client::disposed_error)?;
        if let Some(scope) = scope {
            let guard = scope.guard.clone();
            tokio::task::spawn_blocking(move || guard.check())
                .await
                .map_err(|_| super::client::panic_error())?
                .map_err(|error| BridgeError::from_core(error, None))?;
            let previous = client.shared_account_guard();
            client.bind_shared_account(Some(scope.guard.clone()));
            let restore = LogoutRestore { client, previous };
            restore
                .client
                .clear_ibuaa_ticket()
                .map_err(|error| BridgeError::from_core(error, None))?;
        } else {
            client
                .check_school_requests()
                .map_err(|error| BridgeError::from_core(error, None))?;
        }
        client.bind_shared_account(None);
        self.inner.clear_readers().await;
        self.hangzhou_challenges.clear();
        self.write_intents.lock().await.clear();
        Ok(())
    }

    /// 绑定本机版本。账号名用于比对原始诊断归属和首次接纳同账号的原生会话。
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub async fn bind_shared_account(
        &self,
        scope: &BridgeSharedAccount,
        expected_diagnostics_username: Option<String>,
    ) -> Result<(), BridgeError> {
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        let mut inner = self.inner.lock().await;
        if self.is_disposed.load(std::sync::atomic::Ordering::SeqCst) {
            return Err(super::client::disposed_error());
        }
        let client = inner.as_mut().ok_or_else(super::client::disposed_error)?;
        client.bind_shared_account_with_diagnostics(
            Some(scope.guard.clone()),
            expected_diagnostics_username,
        );
        self.inner.clear_readers().await;
        self.hangzhou_challenges.clear();
        self.write_intents.lock().await.clear();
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
impl BridgeOfflineCache {
    /// 仅释放本进程仓库，等待已交付事务收尾，不停用共享库。
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub async fn close(&self) -> Result<(), BridgeError> {
        let cache = self.cache.clone();
        super::offline::local_task(move || cache.close().map_err(super::offline::cache_error)).await
    }

    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub async fn open_shared(
        config_dir: String,
        account_id: String,
        expected_identity: String,
        mut key: Vec<u8>,
        scope: &BridgeSharedAccount,
    ) -> Result<Self, BridgeError> {
        let guard = scope.guard.clone();
        super::offline::local_task(move || {
            let bytes = <[u8; 32]>::try_from(key.as_slice());
            key.fill(0);
            let bytes =
                bytes.map_err(|_| super::offline::cache_error(core::CacheError::InvalidInput))?;
            core::OfflineCache::open_shared(
                Path::new(&config_dir),
                &account_id,
                &expected_identity,
                core::CacheKey::new(bytes),
                core::CacheLimits::default(),
                guard,
            )
            .map(|cache| Self { cache })
            .map_err(super::offline::cache_error)
        })
        .await
    }
    ///
    /// # Errors
    /// 身份版本已撤销、输入非法或本地存储不可用时返回稳定错误。
    pub async fn clear_or_rebuild_shared(
        config_dir: String,
        account_id: String,
        expected_identity: String,
        mut key: Vec<u8>,
        scope: &BridgeSharedAccount,
    ) -> Result<super::cache_management::BridgeCacheRecovery, BridgeError> {
        let guard = scope.guard.clone();
        super::offline::local_task(move || {
            let bytes = <[u8; 32]>::try_from(key.as_slice());
            key.fill(0);
            let bytes =
                bytes.map_err(|_| super::offline::cache_error(core::CacheError::InvalidInput))?;
            let (cache, report) = core::OfflineCache::clear_or_rebuild_shared(
                Path::new(&config_dir),
                &account_id,
                &expected_identity,
                core::CacheKey::new(bytes),
                core::CacheLimits::default(),
                guard,
            )
            .map_err(super::offline::cache_error)?;
            Ok(super::cache_management::BridgeCacheRecovery {
                cache: cache.map(|cache| Self { cache }),
                report: super::cache_management::map_report(&report),
            })
        })
        .await
    }

    #[must_use]
    pub fn with_shared_account(&self, scope: &BridgeSharedAccount) -> Self {
        Self {
            cache: self.cache.clone().with_shared_account(scope.guard.clone()),
        }
    }
}

#[cfg(test)]
mod tests;
