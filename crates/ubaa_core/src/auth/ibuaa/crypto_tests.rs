use super::*;

#[test]
fn 固定封包向量和篡改检查() {
    assert_eq!(fnv1a(b"hello"), 0x4f9f_2cab);
    let key = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15];
    let iv = [
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
    ];
    let payload = b"UBAA\x00wire";
    let mut encoded = aes_encrypt_with(&key, payload, iv, 12345).unwrap();
    assert_eq!(
        hex::encode(&encoded),
        "101112131415161718191a1b1c1d1e1f4da9f395acdd721c4622a9df9058092f9f48776174bc6bc5586da77b71224466"
    );
    assert_eq!(aes_decrypt(&key, &encoded).unwrap().as_slice(), payload);
    let mut altered_ciphertext = encoded.clone();
    altered_ciphertext[20] ^= 1;
    assert!(aes_decrypt(&key, &altered_ciphertext).is_err());
    encoded[0] ^= 1;
    assert!(aes_decrypt(&key, &encoded).is_err());
    assert!(aes_decrypt(&key, &encoded[..31]).is_err());
}

#[test]
fn 解压限制适用于高压缩比响应() {
    let bytes = vec![42; MAX_BYTES];
    assert_eq!(
        zlib_decompress_bounded(&zlib_compress(&bytes).unwrap())
            .unwrap()
            .as_slice(),
        bytes
    );
    assert!(zlib_decompress_bounded(&zlib_compress(&vec![0; MAX_BYTES + 1]).unwrap()).is_err());
    assert!(zlib_decompress_bounded(b"invalid").is_err());
}

#[test]
fn rsa_按密钥长度分块() {
    use rand::SeedableRng as _;
    use rsa::PrivateKey;
    let key = PrivateKey::new(&mut rand::rngs::StdRng::seed_from_u64(5), 2048).unwrap();
    let bytes = vec![42; 491];
    let ciphertext = rsa_encrypt_chunked(&key.to_public_key(), &bytes).unwrap();
    assert_eq!(ciphertext.len(), 768);
    let plain: Vec<_> = ciphertext
        .chunks(256)
        .flat_map(|chunk| key.decrypt(Pkcs1v15Encrypt, chunk).unwrap())
        .collect();
    assert_eq!(plain, bytes);
}

#[test]
fn 密钥调试格式脱敏() {
    let key = Key::from_slice(&[37; 16]).unwrap();
    assert_eq!(format!("{key:?}"), "Key([REDACTED])");
}
