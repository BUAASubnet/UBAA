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
    pub(crate) generation: u64,
    pub(crate) user: String,
    pub(crate) token: crate::domain::SecretValue,
}
impl std::fmt::Debug for FinanceCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("FinanceCredential([已隐藏])")
    }
}

/// 公寓系统令牌与学号，只在当前路线的内存状态中保存。
#[derive(Clone, Eq, PartialEq)]
pub(crate) struct DormitoryCredential {
    pub(crate) username: String,
    pub(crate) token: crate::domain::SecretValue,
}

impl std::fmt::Debug for DormitoryCredential {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("DormitoryCredential([已隐藏])")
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

/// 预留 120 秒安全余量，避免请求发出瞬间踩中 JWT 边界。
pub(crate) const SPOC_JWT_EXPIRY_MARGIN_SECS: i64 = 120;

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

    /// 解析标准或 `zip: "DEF"` 压缩的 JWT `exp`（Unix 秒）。非 JWT 令牌返回 `None`。
    pub(crate) fn jwt_exp(&self) -> Option<i64> {
        parse_jwt_exp(&self.token)
    }

    /// 令牌按 JWT `exp`（含安全余量）是否已在 `now` 过期。
    pub(crate) fn is_jwt_expired_at(&self, now: i64) -> bool {
        self.jwt_exp()
            .is_some_and(|exp| now.saturating_add(SPOC_JWT_EXPIRY_MARGIN_SECS) >= exp)
    }

    /// 结合签发时间、本地 TTL 与 JWT `exp` 计算有效截止时间（含端值，单位秒）。
    pub(crate) fn effective_expires_at(&self, issued_at: i64, ttl_secs: i64) -> i64 {
        let local_deadline = issued_at.saturating_add(ttl_secs);
        match self.jwt_exp() {
            Some(exp) => local_deadline.min(exp.saturating_sub(SPOC_JWT_EXPIRY_MARGIN_SECS + 1)),
            None => local_deadline,
        }
    }
}

fn parse_jwt_exp(token: &str) -> Option<i64> {
    use base64::Engine as _;
    use std::io::Read as _;

    const MAX_DECOMPRESSED_BYTES: u64 = 16 * 1024;
    let mut parts = token.split('.');
    let header_b64 = parts.next()?;
    let payload_b64 = parts.next()?;
    let _sig = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    let header_bytes = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(header_b64.trim_end_matches('='))
        .ok()?;
    let header: serde_json::Value = serde_json::from_slice(&header_bytes).ok()?;
    let payload_raw = base64::engine::general_purpose::URL_SAFE_NO_PAD
        .decode(payload_b64.trim_end_matches('='))
        .ok()?;
    let compressed = header.get("zip").and_then(serde_json::Value::as_str) == Some("DEF");
    let payload_bytes = if compressed {
        let read_bounded = |reader: &mut dyn std::io::Read| -> Option<Vec<u8>> {
            let mut out = Vec::new();
            reader
                .take(MAX_DECOMPRESSED_BYTES + 1)
                .read_to_end(&mut out)
                .ok()?;
            (out.len() as u64 <= MAX_DECOMPRESSED_BYTES).then_some(out)
        };
        read_bounded(&mut flate2::read::ZlibDecoder::new(payload_raw.as_slice())).or_else(|| {
            read_bounded(&mut flate2::read::DeflateDecoder::new(
                payload_raw.as_slice(),
            ))
        })?
    } else {
        payload_raw
    };
    let claims: serde_json::Value = serde_json::from_slice(&payload_bytes).ok()?;
    claims.get("exp").and_then(serde_json::Value::as_i64)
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

#[derive(Clone)]
struct StoredCredential<T> {
    value: T,
    issued_at: Option<i64>,
    expires_at: Option<i64>,
}

impl<T> StoredCredential<T> {
    fn is_expired_at(&self, now: i64) -> bool {
        self.issued_at.is_some_and(|issued_at| issued_at > now)
            || self.expires_at.is_some_and(|expires_at| now > expires_at)
    }
}

/// 业务凭据的路线内存槽位。每个字段实例拥有独立的登录锁和失效代次。
pub(crate) struct CredentialState<T> {
    credential: SyncMutex<Option<StoredCredential<T>>>,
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
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(StoredCredential {
            value,
            issued_at: None,
            expires_at: None,
        });
    }

    fn store_entry(&self, generation: u64, entry: StoredCredential<T>) -> bool {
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
        *cached = Some(entry);
        true
    }

    pub(crate) fn store_credential(&self, generation: u64, value: T) -> bool {
        self.store_entry(
            generation,
            StoredCredential {
                value,
                issued_at: None,
                expires_at: None,
            },
        )
    }

    pub(crate) fn store_credential_with_lease(
        &self,
        generation: u64,
        value: T,
        issued_at: i64,
        expires_at: i64,
    ) -> bool {
        self.store_entry(
            generation,
            StoredCredential {
                value,
                issued_at: Some(issued_at),
                expires_at: Some(expires_at),
            },
        )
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
        if cached.as_ref().map(|entry| &entry.value) == Some(rejected) {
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
            .as_ref()
            .map(|entry| entry.value.clone())
    }

    pub(crate) fn credential_at(&self, now: i64) -> Option<T> {
        self.credential_with_lease_at(now).map(|(value, _)| value)
    }

    pub(crate) fn credential_with_lease_at(&self, now: i64) -> Option<(T, Option<i64>)> {
        let mut cached = self
            .credential
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if cached
            .as_ref()
            .is_some_and(|entry| entry.is_expired_at(now))
        {
            *cached = None;
            return None;
        }
        cached
            .as_ref()
            .map(|entry| (entry.value.clone(), entry.issued_at))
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
