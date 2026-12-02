//! i 北航原生协议的 RSA、AES 封包和有界 zlib 解压。

use std::io::{Read, Write};

use aes::Aes128;
use cipher::{BlockModeDecrypt, BlockModeEncrypt, KeyIvInit, block_padding::Pkcs7};
use flate2::{Compression, read::ZlibDecoder, write::ZlibEncoder};
use rand::RngExt as _;
use rsa::{
    Pkcs1v15Encrypt, PublicKey, pkcs1::DecodeRsaPublicKey as _, pkcs8::DecodePublicKey as _,
    traits::PublicKeyParts as _,
};
use zeroize::Zeroizing;

use super::{NativeError::Invalid, NativeResult, wire::MAX_BYTES};

pub(super) struct Key(Zeroizing<[u8; 16]>);

impl Key {
    pub(super) fn from_slice(bytes: &[u8]) -> NativeResult<Self> {
        Ok(Self(Zeroizing::new(bytes.try_into().map_err(|_| Invalid)?)))
    }

    pub(super) fn random_nonzero() -> Self {
        let mut bytes = Zeroizing::new([0; 16]);
        let mut rng = rand::rng();
        for byte in bytes.iter_mut() {
            *byte = rng.random_range(1..=255);
        }
        Self(bytes)
    }

    pub(super) fn as_bytes(&self) -> &[u8; 16] {
        &self.0
    }
}

impl std::fmt::Debug for Key {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("Key([REDACTED])")
    }
}

pub(super) fn fnv1a(data: &[u8]) -> u32 {
    data.iter().fold(2_166_136_261, |hash, byte| {
        (hash ^ u32::from(*byte)).wrapping_mul(16_777_619)
    })
}

pub(super) fn public_key(der: &[u8]) -> NativeResult<PublicKey> {
    let key = PublicKey::from_public_key_der(der)
        .or_else(|_| PublicKey::from_pkcs1_der(der))
        .map_err(|_| Invalid)?;
    if key.n().bit_width() != 2048 {
        return Err(Invalid);
    }
    Ok(key)
}

pub(super) fn rsa_encrypt_chunked(key: &PublicKey, payload: &[u8]) -> NativeResult<Vec<u8>> {
    let mut rng = rand::rng();
    let mut output = Vec::new();
    for chunk in payload.chunks(key.size() - 11) {
        output.extend(
            key.encrypt(&mut rng, Pkcs1v15Encrypt, chunk)
                .map_err(|_| Invalid)?,
        );
    }
    Ok(output)
}

pub(super) fn aes_encrypt(key: &[u8; 16], payload: &[u8]) -> NativeResult<Vec<u8>> {
    aes_encrypt_with(
        key,
        payload,
        rand::random(),
        rand::rng().random_range(0..32768),
    )
}

fn aes_encrypt_with(
    key: &[u8; 16],
    payload: &[u8],
    iv: [u8; 16],
    nonce: u32,
) -> NativeResult<Vec<u8>> {
    let mut plain = Zeroizing::new(Vec::with_capacity(payload.len() + 24));
    plain.extend_from_slice(payload);
    plain.extend(nonce.to_le_bytes());
    let checksum = fnv1a(&plain).to_be_bytes();
    plain.extend(checksum);
    let size = plain.len();
    plain.resize(size + 16, 0);
    let encrypted = cbc::Encryptor::<Aes128>::new(key.into(), (&iv).into())
        .encrypt_padded::<Pkcs7>(&mut plain, size)
        .map_err(|_| Invalid)?;
    let mut output = iv.to_vec();
    output.extend_from_slice(encrypted);
    Ok(output)
}

pub(super) fn aes_decrypt(key: &[u8; 16], envelope: &[u8]) -> NativeResult<Zeroizing<Vec<u8>>> {
    if envelope.len() < 32 || !envelope.len().is_multiple_of(16) {
        return Err(Invalid);
    }
    let (iv, ciphertext) = envelope.split_at(16);
    let mut buffer = Zeroizing::new(ciphertext.to_vec());
    let clear = cbc::Decryptor::<Aes128>::new_from_slices(key, iv)
        .map_err(|_| Invalid)?
        .decrypt_padded::<Pkcs7>(&mut buffer)
        .map_err(|_| Invalid)?;
    let size = clear.len().checked_sub(8).ok_or(Invalid)?;
    let (checked, hash) = clear.split_at(size + 4);
    if fnv1a(checked).to_be_bytes() != hash {
        return Err(Invalid);
    }
    Ok(Zeroizing::new(clear[..size].to_vec()))
}

pub(super) fn zlib_compress(bytes: &[u8]) -> NativeResult<Zeroizing<Vec<u8>>> {
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
    encoder.write_all(bytes).map_err(|_| Invalid)?;
    Ok(Zeroizing::new(encoder.finish().map_err(|_| Invalid)?))
}

pub(super) fn zlib_decompress_bounded(bytes: &[u8]) -> NativeResult<Zeroizing<Vec<u8>>> {
    let mut result = Zeroizing::new(Vec::new());
    ZlibDecoder::new(bytes)
        .take(MAX_BYTES as u64 + 1)
        .read_to_end(&mut result)
        .map_err(|_| Invalid)?;
    if result.len() > MAX_BYTES {
        return Err(Invalid);
    }
    Ok(result)
}

#[cfg(test)]
#[path = "crypto_tests.rs"]
mod tests;
