//! 口令只包裹根密钥。数据文件直接认证线上头部字节，换口令无需重写数据。
use super::{gzip_compress, gzip_decompress_bounded};
use aes_gcm::{
    Aes256Gcm, KeyInit, Nonce,
    aead::{Aead, Payload},
};
use argon2::{Algorithm, Argon2, Params, Version};
use base64::{Engine as _, engine::general_purpose::STANDARD};
use hkdf::Hkdf;
use rand::RngExt;
use serde::{Deserialize, Serialize};
use sha2::Sha256;
use std::fmt;
use uuid::Uuid;
use zeroize::Zeroizing;

const MAX_HEADER: usize = 4096;
const AES: &str = "AES-256-GCM";

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct CryptoError;
impl fmt::Display for CryptoError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("同步密钥或加密文件无效")
    }
}
impl std::error::Error for CryptoError {}
type Result<T> = std::result::Result<T, CryptoError>;

pub struct RootVaultKey(Zeroizing<[u8; 32]>);
impl fmt::Debug for RootVaultKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("RootVaultKey([REDACTED])")
    }
}
impl RootVaultKey {
    #[must_use]
    pub fn from_bytes(bytes: [u8; 32]) -> Self {
        Self(Zeroizing::new(bytes))
    }
    #[must_use]
    pub fn as_bytes(&self) -> &[u8; 32] {
        &self.0
    }
    /// # Errors
    /// 安全存储中的值必须是 32 字节密钥的标准 Base64 编码。
    pub fn from_base64(text: &str) -> Result<Self> {
        let mut key = Self::from_bytes([0; 32]);
        if STANDARD
            .decode_slice(text, &mut key.0[..])
            .map_err(|_| CryptoError)?
            != 32
        {
            return Err(CryptoError);
        }
        Ok(key)
    }
    #[must_use]
    pub fn to_base64(&self) -> Zeroizing<String> {
        Zeroizing::new(STANDARD.encode(self.as_bytes()))
    }

    fn expand(&self, vault: Uuid, info: &[u8], output: &mut [u8]) -> Result<()> {
        Hkdf::<Sha256>::new(Some(vault.as_bytes()), self.as_bytes())
            .expand(info, output)
            .map_err(|_| CryptoError)
    }
    // 用独立用途的 UUID 识别安全存储中的旧密钥，换口令时不需要再输入旧口令。
    pub(crate) fn key_id(&self, vault: Uuid) -> Result<Uuid> {
        let mut id = [0; 16];
        self.expand(vault, b"ubaa-sync-v1/key-id", &mut id)?;
        Ok(uuid::Builder::from_custom_bytes(id).into_uuid())
    }
    fn cipher(&self, vault: Uuid, purpose: KeyPurpose) -> Result<Aes256Gcm> {
        let mut key = Zeroizing::new([0; 32]);
        self.expand(vault, purpose.info(), &mut key[..])?;
        Ok(Aes256Gcm::new((&*key).into()))
    }
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum KeyPurpose {
    Data,
    Secrets,
}
impl KeyPurpose {
    #[must_use]
    pub const fn info(self) -> &'static [u8] {
        match self {
            Self::Data => b"ubaa-sync-v1/data",
            Self::Secrets => b"ubaa-sync-v1/secrets",
        }
    }
}

#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct Argon2Params {
    pub algorithm: String,
    pub version: u32,
    pub memory_kib: u32,
    pub iterations: u32,
    pub parallelism: u32,
    pub salt: String,
}
impl Argon2Params {
    fn fresh() -> Self {
        #[cfg(not(test))]
        let (memory_kib, iterations, parallelism) = (65536, 3, 4);
        #[cfg(test)]
        let (memory_kib, iterations, parallelism) = (8192, 1, 1);
        Self {
            algorithm: "argon2id".into(),
            version: 19,
            memory_kib,
            iterations,
            parallelism,
            salt: STANDARD.encode(rand::rng().random::<[u8; 16]>()),
        }
    }
    fn params(&self) -> Result<(Params, [u8; 16])> {
        if self.algorithm != "argon2id"
            || self.version != 19
            || !(8192..=262_144).contains(&self.memory_kib)
            || !(1..=10).contains(&self.iterations)
            || !(1..=8).contains(&self.parallelism)
        {
            return Err(CryptoError);
        }
        Ok((
            Params::new(self.memory_kib, self.iterations, self.parallelism, Some(32))
                .map_err(|_| CryptoError)?,
            decode(&self.salt)?,
        ))
    }
    fn cipher(&self, passphrase: &str) -> Result<Aes256Gcm> {
        if passphrase.is_empty() {
            return Err(CryptoError);
        }
        let (params, salt) = self.params()?;
        let mut key = Zeroizing::new([0; 32]);
        Argon2::new(Algorithm::Argon2id, Version::V0x13, params)
            .hash_password_into(passphrase.as_bytes(), &salt, &mut key[..])
            .map_err(|_| CryptoError)?;
        Ok(Aes256Gcm::new((&*key).into()))
    }
}
fn decode<const N: usize>(s: &str) -> Result<[u8; N]> {
    let mut bytes = [0; N];
    if STANDARD
        .decode_slice(s, &mut bytes)
        .map_err(|_| CryptoError)?
        != N
    {
        return Err(CryptoError);
    }
    Ok(bytes)
}
#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct AesGcmWrap {
    pub algorithm: String,
    pub nonce: String,
    pub wrapped_key: String,
}

#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct KeyEnvelope {
    pub schema: u32,
    pub vault_id: Uuid,
    pub key_id: Uuid,
    pub version: u64,
    pub kdf: Argon2Params,
    pub wrap: AesGcmWrap,
}
impl KeyEnvelope {
    fn aad(&self) -> Result<Vec<u8>> {
        serde_json::to_vec(&(self.schema, self.vault_id, self.key_id, self.version))
            .map_err(|_| CryptoError)
    }
    pub(crate) fn validate(&self) -> Result<()> {
        if self.schema != 1
            || self.vault_id.is_nil()
            || self.key_id.is_nil()
            || self.version == 0
            || self.wrap.algorithm != AES
        {
            return Err(CryptoError);
        }
        self.kdf.params()?;
        decode::<12>(&self.wrap.nonce)?;
        decode::<48>(&self.wrap.wrapped_key)?;
        Ok(())
    }
}
fn wrap(vault_id: Uuid, version: u64, rvk: &RootVaultKey, passphrase: &str) -> Result<KeyEnvelope> {
    let nonce: [u8; 12] = rand::rng().random();
    let mut envelope = KeyEnvelope {
        schema: 1,
        vault_id,
        key_id: rvk.key_id(vault_id)?,
        version,
        kdf: Argon2Params::fresh(),
        wrap: AesGcmWrap {
            algorithm: AES.into(),
            nonce: STANDARD.encode(nonce),
            wrapped_key: String::new(),
        },
    };
    let encrypted = envelope
        .kdf
        .cipher(passphrase)?
        .encrypt(
            &Nonce::from(nonce),
            Payload {
                msg: rvk.as_bytes(),
                aad: &envelope.aad()?,
            },
        )
        .map_err(|_| CryptoError)?;
    envelope.wrap.wrapped_key = STANDARD.encode(encrypted);
    Ok(envelope)
}
/// # Errors
/// 口令为空或密钥包裹失败。
pub fn create_vault(passphrase: &str) -> Result<(KeyEnvelope, RootVaultKey)> {
    let rvk = RootVaultKey::from_bytes(rand::rng().random());
    Ok((wrap(Uuid::new_v4(), 1, &rvk, passphrase)?, rvk))
}
/// # Errors
/// 参数超限、口令错误或密钥信封损坏。
pub fn unlock_vault(envelope: &KeyEnvelope, passphrase: &str) -> Result<RootVaultKey> {
    envelope.validate()?;
    let bytes = Zeroizing::new(
        envelope
            .kdf
            .cipher(passphrase)?
            .decrypt(
                &Nonce::from(decode::<12>(&envelope.wrap.nonce)?),
                Payload {
                    msg: &decode::<48>(&envelope.wrap.wrapped_key)?,
                    aad: &envelope.aad()?,
                },
            )
            .map_err(|_| CryptoError)?,
    );
    let key = RootVaultKey::from_bytes(bytes.as_slice().try_into().map_err(|_| CryptoError)?);
    if key.key_id(envelope.vault_id)? != envelope.key_id {
        return Err(CryptoError);
    }
    Ok(key)
}
/// # Errors
/// 根密钥不匹配、版本溢出或新口令无效。
pub fn rewrap_vault_passphrase(
    current: &KeyEnvelope,
    rvk: &RootVaultKey,
    new_passphrase: &str,
) -> Result<KeyEnvelope> {
    current.validate()?;
    if rvk.key_id(current.vault_id)? != current.key_id {
        return Err(CryptoError);
    }
    wrap(
        current.vault_id,
        current.version.checked_add(1).ok_or(CryptoError)?,
        rvk,
        new_passphrase,
    )
}
#[must_use]
pub fn generate_recovery_passphrase() -> Zeroizing<String> {
    const ALPHABET: &[u8; 32] = b"0123456789ABCDEFGHJKMNPQRSTVWXYZ";
    let mut code = Zeroizing::new(String::with_capacity(29));
    let mut rng = rand::rng();
    for i in 0..24 {
        if i > 0 && i % 4 == 0 {
            code.push('-');
        }
        code.push(char::from(ALPHABET[rng.random_range(0..32)]));
    }
    code
}

#[derive(Clone, Debug, Serialize, Deserialize, Eq, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct EnvelopeHeader {
    pub format_version: u32,
    pub vault_id: Uuid,
    pub key_id: Uuid,
    pub domain: String,
    pub publisher: Uuid,
    pub object_tag: String,
    pub compression: String,
    pub nonce: String,
}
/// # Errors
/// 头部超过 4 KiB、压缩或加密失败。
#[allow(clippy::too_many_arguments)]
pub fn encrypt_payload(
    rvk: &RootVaultKey,
    purpose: KeyPurpose,
    vault_id: Uuid,
    key_id: Uuid,
    domain: &str,
    publisher: Uuid,
    object_tag: &str,
    plaintext: &[u8],
) -> Result<Vec<u8>> {
    let nonce: [u8; 12] = rand::rng().random();
    let header = EnvelopeHeader {
        format_version: 1,
        vault_id,
        key_id,
        domain: domain.into(),
        publisher,
        object_tag: object_tag.into(),
        compression: "gzip".into(),
        nonce: STANDARD.encode(nonce),
    };
    let aad = serde_json::to_vec(&header).map_err(|_| CryptoError)?;
    if aad.len() > MAX_HEADER {
        return Err(CryptoError);
    }
    let compressed = Zeroizing::new(gzip_compress(plaintext).map_err(|_| CryptoError)?);
    let ciphertext = rvk
        .cipher(vault_id, purpose)?
        .encrypt(
            &Nonce::from(nonce),
            Payload {
                msg: &compressed,
                aad: &aad,
            },
        )
        .map_err(|_| CryptoError)?;
    let mut bytes = Vec::with_capacity(8 + aad.len() + ciphertext.len());
    bytes.extend(b"UBAE");
    bytes.extend(
        u32::try_from(aad.len())
            .map_err(|_| CryptoError)?
            .to_be_bytes(),
    );
    bytes.extend(aad);
    bytes.extend(ciphertext);
    Ok(bytes)
}
fn split(bytes: &[u8]) -> Result<(EnvelopeHeader, &[u8], &[u8])> {
    let frame = bytes.strip_prefix(b"UBAE").ok_or(CryptoError)?;
    let (len, body) = frame.split_first_chunk::<4>().ok_or(CryptoError)?;
    let n = u32::from_be_bytes(*len) as usize;
    if n > MAX_HEADER || body.len() < n + 16 {
        return Err(CryptoError);
    }
    let (aad, ciphertext) = body.split_at(n);
    let header: EnvelopeHeader = serde_json::from_slice(aad).map_err(|_| CryptoError)?;
    if header.format_version != 1 || header.compression != "gzip" {
        return Err(CryptoError);
    }
    Ok((header, aad, ciphertext))
}
/// 未认证的头部只用于跳过重置前其他保险库的文件。
pub(crate) fn header(bytes: &[u8]) -> Result<EnvelopeHeader> {
    Ok(split(bytes)?.0)
}
/// # Errors
/// 文件身份或认证标签不符、格式无效或解压超过预算。
#[allow(clippy::too_many_arguments)]
pub fn decrypt_payload(
    rvk: &RootVaultKey,
    purpose: KeyPurpose,
    expected_vault_id: Uuid,
    expected_domain: &str,
    expected_publisher: Uuid,
    expected_tag: &str,
    bytes: &[u8],
    max_plain_bytes: usize,
) -> Result<Vec<u8>> {
    let (h, aad, msg) = split(bytes)?;
    if h.vault_id != expected_vault_id
        || h.domain != expected_domain
        || h.publisher != expected_publisher
        || h.object_tag != expected_tag
    {
        return Err(CryptoError);
    }
    let compressed = Zeroizing::new(
        rvk.cipher(h.vault_id, purpose)?
            .decrypt(&Nonce::from(decode::<12>(&h.nonce)?), Payload { msg, aad })
            .map_err(|_| CryptoError)?,
    );
    gzip_decompress_bounded(&compressed, max_plain_bytes).map_err(|_| CryptoError)
}
