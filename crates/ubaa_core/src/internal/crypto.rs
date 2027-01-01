//! 账号主密钥和分域认证加密。

use aes_gcm::{
    Aes256Gcm, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use hkdf::Hkdf;
use rand::{TryRng, rngs::SysRng};
use sha2::Sha256;
use zeroize::Zeroizing;

const VERSION: u8 = 1;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum KeyDomain {
    Session,
    UserPrivate,
    Ai,
    Cache,
    Notifications,
}
impl KeyDomain {
    const fn label(self) -> &'static [u8] {
        match self {
            Self::Session => b"ubaa.account.v3.session",
            Self::UserPrivate => b"ubaa.account.v3.user-private",
            Self::Ai => b"ubaa.account.v3.ai",
            Self::Cache => b"ubaa.account.v3.cache",
            Self::Notifications => b"ubaa.account.v3.notifications",
        }
    }
}

#[derive(Debug)]
pub struct CryptoError;
impl std::fmt::Display for CryptoError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("账号密钥或密文处理失败")
    }
}
impl std::error::Error for CryptoError {}

pub struct AccountKey(Zeroizing<[u8; 32]>);
pub struct AccountCipher(Aes256Gcm);
impl AccountKey {
    #[must_use]
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(Zeroizing::new(bytes))
    }
    /// # Errors
    /// 密钥长度必须为 32 字节。
    pub fn from_slice(bytes: &[u8]) -> Result<Self, CryptoError> {
        let mut key = Zeroizing::new([0u8; 32]);
        if bytes.len() != key.len() {
            return Err(CryptoError);
        }
        key.copy_from_slice(bytes);
        Ok(Self(key))
    }
    /// # Errors
    /// 系统随机数生成器不可用时失败。
    pub fn generate() -> Result<Self, CryptoError> {
        let mut key = Self::from_bytes([0; 32]);
        SysRng
            .try_fill_bytes(&mut *key.0)
            .map_err(|_| CryptoError)?;
        Ok(key)
    }
    #[must_use]
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
    /// # Panics
    /// 仅当 HKDF 拒绝固定的 32 字节输出长度时触发。
    #[must_use]
    pub fn derive_cipher(&self, domain: KeyDomain) -> AccountCipher {
        let mut key = Zeroizing::new([0_u8; 32]);
        Hkdf::<Sha256>::new(Some(b"ubaa.account.v3.hkdf"), self.as_bytes())
            .expand(domain.label(), &mut *key)
            .expect("固定派生长度为 32 字节");
        AccountCipher(Aes256Gcm::new((&*key).into()))
    }
}
impl AccountCipher {
    /// # Errors
    /// 无法生成随机数或加密时失败。
    pub fn seal(&self, aad: &[u8], plaintext: &[u8]) -> Result<Vec<u8>, CryptoError> {
        let mut nonce = [0; 12];
        SysRng.try_fill_bytes(&mut nonce).map_err(|_| CryptoError)?;
        let ciphertext = self
            .0
            .encrypt(
                &Nonce::from(nonce),
                Payload {
                    msg: plaintext,
                    aad,
                },
            )
            .map_err(|_| CryptoError)?;
        let mut sealed = Vec::with_capacity(13 + ciphertext.len());
        sealed.push(VERSION);
        sealed.extend(nonce);
        sealed.extend(ciphertext);
        Ok(sealed)
    }
    /// # Errors
    /// 格式版本、长度或认证标签不匹配时失败。
    pub fn open(&self, aad: &[u8], sealed: &[u8]) -> Result<Zeroizing<Vec<u8>>, CryptoError> {
        if sealed.len() < 29 || sealed[0] != VERSION {
            return Err(CryptoError);
        }
        self.0
            .decrypt(
                sealed[1..13].try_into().map_err(|_| CryptoError)?,
                Payload {
                    msg: &sealed[13..],
                    aad,
                },
            )
            .map(Zeroizing::new)
            .map_err(|_| CryptoError)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 同一主密钥下各域隔离并拒绝篡改() {
        use KeyDomain::{Ai, Cache, Notifications, Session, UserPrivate};
        let key = AccountKey::generate().unwrap();
        let domains = [Session, UserPrivate, Ai, Cache, Notifications];
        for domain in domains {
            let cipher = key.derive_cipher(domain);
            let sealed = cipher.seal(b"account", b"test").unwrap();
            assert_eq!(sealed.len(), 33);
            for other in domains {
                let result = key.derive_cipher(other).open(b"account", &sealed);
                if domain == other {
                    assert_eq!(&**result.unwrap(), b"test");
                } else {
                    assert!(result.is_err());
                }
            }
            assert!(cipher.open(b"other", &sealed).is_err());
            for i in [0, 1, 13, 32] {
                let mut changed = sealed.clone();
                changed[i] ^= 1;
                assert!(cipher.open(b"account", &changed).is_err());
            }
        }
    }
}
