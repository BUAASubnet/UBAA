use aes_gcm::{
    Aes256Gcm, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use hmac::{Hmac, Mac};
use rand::{TryRng, rngs::SysRng};
use sha2::Sha256;
use zeroize::Zeroizing;

use crate::AiError;

pub(super) struct Cipher(Aes256Gcm);

impl Cipher {
    // 固定用途和账号别名共同参与派生，避免复用业务缓存的加密材料。
    pub(super) fn derive(account_key: &[u8; 32], alias: &str) -> Result<Self, AiError> {
        Self::derive_for(account_key, b"ubaa.ai.personal-memories.v1\0", alias)
    }

    pub(super) fn for_sync(sync_key: &[u8; 32], owner: &str) -> Result<Self, AiError> {
        Self::derive_for(sync_key, b"ubaa.ai.sync.v1\0", owner)
    }

    fn derive_for(account_key: &[u8; 32], domain: &[u8], alias: &str) -> Result<Self, AiError> {
        let mut mac = Hmac::<Sha256>::new_from_slice(account_key).map_err(|_| AiError::History)?;
        mac.update(domain);
        mac.update(alias.as_bytes());
        let key: Zeroizing<[u8; 32]> = Zeroizing::new(mac.finalize().into_bytes().into());
        Ok(Self(Aes256Gcm::new((&*key).into())))
    }

    pub(super) fn seal(&self, aad: &[u8], msg: &[u8]) -> Result<Vec<u8>, AiError> {
        let mut nonce = [0; 12];
        SysRng
            .try_fill_bytes(&mut nonce)
            .map_err(|_| AiError::History)?;
        let ciphertext = self
            .0
            .encrypt(&Nonce::from(nonce), Payload { msg, aad })
            .map_err(|_| AiError::History)?;
        let mut bytes = nonce.to_vec();
        bytes.extend(ciphertext);
        Ok(bytes)
    }

    pub(super) fn open(&self, aad: &[u8], bytes: &[u8]) -> Result<Zeroizing<Vec<u8>>, AiError> {
        let (nonce, msg) = bytes.split_at_checked(12).ok_or(AiError::History)?;
        self.0
            .decrypt(
                nonce.try_into().map_err(|_| AiError::History)?,
                Payload { msg, aad },
            )
            .map(Zeroizing::new)
            .map_err(|_| AiError::History)
    }
}
