//! 路线内业务凭据及其单飞/失效状态。

use std::sync::Mutex as SyncMutex;
use std::sync::atomic::{AtomicU64, Ordering};

#[cfg(test)]
use std::sync::{Arc, Condvar, Mutex as TestMutex};

use serde::{Deserialize, Serialize};
use tokio::sync::Mutex;

/// 财务查询系统令牌，只在当前路线的内存状态中保存。
#[derive(Clone, Eq, PartialEq)]
pub(crate) struct FinanceCredential {
    pub(crate) user: String,
    pub(crate) token: crate::domain::SecretValue,
}
impl std::fmt::Debug for FinanceCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("FinanceCredential([已隐藏])")
    }
}

/// 博雅业务令牌，只在当前路线的内存状态中保存。
#[derive(Clone)]
pub(crate) struct BykcCredential {
    pub(crate) token: String,
}

impl std::fmt::Debug for BykcCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("BykcCredential")
            .field("token", &"[已隐藏]")
            .finish()
    }
}

/// 图书馆业务令牌，只在当前路线的内存状态中保存。
#[derive(Clone, Eq, PartialEq)]
pub(crate) struct LibBookCredential {
    pub(crate) token: String,
}

impl std::fmt::Debug for LibBookCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("LibBookCredential")
            .field("token", &"[已隐藏]")
            .finish()
    }
}

/// 阳光打卡业务凭据，绑定当前路线，可由只读 worker 缓存。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub(crate) struct YgdkCredential {
    pub(crate) uid: i32,
    pub(crate) token: String,
}

impl std::fmt::Debug for YgdkCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("YgdkCredential")
            .field("uid", &self.uid)
            .field("token", &"[已隐藏]")
            .finish()
    }
}

/// iClass 业务凭据，只在当前路线的内存状态中保存。
#[derive(Clone, PartialEq, Eq)]
pub(crate) struct SigninCredential {
    pub(crate) user_id: String,
    pub(crate) session_id: String,
}

impl std::fmt::Debug for SigninCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("SigninCredential")
            .field("user_id", &"[已隐藏]")
            .field("session_id", &"[已隐藏]")
            .finish()
    }
}

/// SPOC 业务凭据，绑定当前路线，可由只读 worker 缓存。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub(crate) struct SpocCredential {
    pub(crate) token: String,
    pub(crate) role: String,
}

impl SpocCredential {
    pub(crate) fn new(token: String, role: String) -> Self {
        Self { token, role }
    }

    pub(crate) fn token_header(&self) -> String {
        format!("Inco-{}", self.token)
    }
}

impl std::fmt::Debug for SpocCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("SpocCredential")
            .field("token", &"[已隐藏]")
            .field("role", &self.role)
            .finish()
    }
}

/// 业务凭据的路线内存槽位。每个字段实例拥有独立的登录锁和失效代次。
pub(crate) struct CredentialState<T> {
    credential: SyncMutex<Option<T>>,
    login: Mutex<()>,
    invalidations: AtomicU64,
    #[cfg(test)]
    store_hook: TestMutex<Option<(bool, Arc<StoreCredentialHook>)>>,
}

impl<T> Default for CredentialState<T> {
    fn default() -> Self {
        Self {
            credential: SyncMutex::new(None),
            login: Mutex::new(()),
            invalidations: AtomicU64::new(0),
            #[cfg(test)]
            store_hook: TestMutex::new(None),
        }
    }
}

impl<T> std::fmt::Debug for CredentialState<T> {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("CredentialState")
            .field("generation", &self.generation())
            .field("credential", &"[已隐藏]")
            .finish()
    }
}

impl<T> CredentialState<T> {
    pub(crate) fn generation(&self) -> u64 {
        self.invalidations.load(Ordering::Acquire)
    }

    fn replace_credential(&self, value: T) {
        *self
            .credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(value);
    }

    pub(crate) fn store_credential(&self, generation: u64, value: T) -> bool {
        #[cfg(test)]
        self.pause_store(true);
        let mut cached = self
            .credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if self.generation() != generation {
            return false;
        }
        #[cfg(test)]
        self.pause_store(false);
        *cached = Some(value);
        true
    }

    pub(crate) fn clear_credential(&self) {
        *self
            .credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
    }

    pub(crate) fn clear(&self) {
        self.invalidations.fetch_add(1, Ordering::AcqRel);
        self.clear_credential();
    }

    pub(crate) async fn login_guard(&self) -> tokio::sync::MutexGuard<'_, ()> {
        self.login.lock().await
    }

    #[cfg(test)]
    fn pause_store(&self, before_lock: bool) {
        let hook = self
            .store_hook
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some((checkpoint, hook)) = hook
            && checkpoint == before_lock
        {
            hook.pause();
        }
    }
}

impl<T: PartialEq> CredentialState<T> {
    pub(crate) fn clear_credential_if_matches(&self, rejected: &T) {
        let mut cached = self
            .credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if cached.as_ref() == Some(rejected) {
            self.invalidations.fetch_add(1, Ordering::AcqRel);
            *cached = None;
        }
    }
}

impl<T: Clone> CredentialState<T> {
    pub(crate) fn credential(&self) -> Option<T> {
        self.credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone()
    }
}

impl CredentialState<String> {
    pub(crate) fn set(&self, token: String) {
        self.replace_credential(token);
    }

    pub(crate) fn token(&self) -> Option<String> {
        self.credential()
    }
}

impl CredentialState<BykcCredential> {
    pub(crate) fn set(&self, value: BykcCredential) {
        self.replace_credential(value);
    }
}

impl CredentialState<LibBookCredential> {
    pub(crate) fn set(&self, value: LibBookCredential) {
        self.replace_credential(value);
    }
}

#[cfg(test)]
impl CredentialState<YgdkCredential> {
    pub(crate) fn set(&self, value: YgdkCredential) {
        let _ = self.store_credential(self.generation(), value);
    }

    pub(crate) fn set_store_hook(&self, hook: Arc<StoreCredentialHook>) {
        *self
            .store_hook
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some((true, hook));
    }
}

impl CredentialState<SigninCredential> {
    pub(super) fn seed_if_empty(&self, value: SigninCredential) {
        self.credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .get_or_insert(value);
    }

    #[cfg(test)]
    pub(crate) fn set_store_hook(&self, hook: Arc<StoreCredentialHook>) {
        *self
            .store_hook
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some((false, hook));
    }
}

pub(crate) type CgyyState = CredentialState<String>;
pub(crate) type BykcState = CredentialState<BykcCredential>;
pub(crate) type LibBookState = CredentialState<LibBookCredential>;
pub(crate) type YgdkState = CredentialState<YgdkCredential>;
pub(crate) type SigninState = CredentialState<SigninCredential>;
pub(crate) type SpocState = CredentialState<SpocCredential>;

#[cfg(test)]
#[derive(Default)]
pub(crate) struct StoreCredentialHook {
    flags: TestMutex<(bool, bool)>,
    signal: Condvar,
}

#[cfg(test)]
impl StoreCredentialHook {
    fn pause(&self) {
        let mut flags = self
            .flags
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        flags.0 = true;
        self.signal.notify_all();
        while !flags.1 {
            flags = self
                .signal
                .wait(flags)
                .unwrap_or_else(std::sync::PoisonError::into_inner);
        }
    }

    pub(crate) fn wait_until_paused(&self) {
        let mut flags = self
            .flags
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        while !flags.0 {
            flags = self
                .signal
                .wait(flags)
                .unwrap_or_else(std::sync::PoisonError::into_inner);
        }
    }

    pub(crate) fn release(&self) {
        let mut flags = self
            .flags
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        flags.1 = true;
        self.signal.notify_all();
    }
}

#[cfg(test)]
mod tests {
    use super::{YgdkCredential, YgdkState};

    #[test]
    fn 阳光打卡状态调试输出不泄露令牌() {
        let state = YgdkState::default();
        state.set(YgdkCredential {
            uid: 42,
            token: "ygdk-state-secret-token".into(),
        });
        let rendered = format!("{state:?}");
        assert!(!rendered.contains("ygdk-state-secret-token"));
    }
}
