//! 查询键明文索引，账号和完整查询键共同认证载荷。
use super::{CacheError, CacheQuery, CacheResult};
use crate::crypto::{AccountCipher, AccountKey, KeyDomain};
use serde::{Serialize, de::DeserializeOwned};
pub(crate) struct Crypto {
    cipher: AccountCipher,
    account: String,
    #[cfg(test)]
    calls: std::cell::Cell<usize>,
}
impl CacheQuery {
    pub(crate) fn key(&self) -> CacheResult<String> {
        serde_json::to_string(self).map_err(|_| CacheError::InvalidInput)
    }
}
impl Crypto {
    pub fn new(account: &str, key: &AccountKey) -> Self {
        Self {
            cipher: key.derive_cipher(KeyDomain::Cache),
            account: account.into(),
            #[cfg(test)]
            calls: std::cell::Cell::default(),
        }
    }
    #[cfg(test)]
    pub fn decrypt_count(&self) -> usize {
        self.calls.get()
    }
    fn aad(&self, key: &str) -> String {
        format!("{}:{key}", self.account)
    }
    pub fn seal(&self, value: &impl Serialize, key: &str) -> CacheResult<Vec<u8>> {
        let bytes = serde_json::to_vec(value).map_err(|_| CacheError::InvalidInput)?;
        self.cipher
            .seal(self.aad(key).as_bytes(), &bytes)
            .map_err(|_| CacheError::Unavailable)
    }
    pub fn open<T: DeserializeOwned>(&self, bytes: &[u8], key: &str) -> CacheResult<T> {
        #[cfg(test)]
        self.calls.set(self.calls.get() + 1);
        let bytes = self
            .cipher
            .open(self.aad(key).as_bytes(), bytes)
            .map_err(|_| CacheError::Corrupt)?;
        serde_json::from_slice(&bytes).map_err(|_| CacheError::Corrupt)
    }
}
