use flate2::{Compression, read::MultiGzDecoder, write::GzEncoder};
use std::io::{self, Read, Write};

/// # Errors
/// 压缩或写入失败时返回编码错误。
pub fn gzip_compress(bytes: &[u8]) -> io::Result<Vec<u8>> {
    let mut writer = GzEncoder::new(Vec::new(), Compression::default());
    writer.write_all(bytes)?;
    writer.finish()
}

/// 多段 gzip 共用同一个解压预算。
/// # Errors
/// 格式损坏、校验失败或正文超限时拒绝整份数据。
pub fn gzip_decompress_bounded(bytes: &[u8], max_bytes: usize) -> io::Result<Vec<u8>> {
    let mut decoded = Vec::new();
    MultiGzDecoder::new(bytes)
        .take((max_bytes as u64).saturating_add(1))
        .read_to_end(&mut decoded)?;
    if decoded.len() > max_bytes {
        return Err(io::Error::new(
            io::ErrorKind::InvalidData,
            "同步正文解压后超限",
        ));
    }
    Ok(decoded)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 解压检查截断和跨段总长度() {
        let data = vec![0; 1024 * 1024];
        let mut bytes = gzip_compress(&data).unwrap();
        assert_eq!(gzip_decompress_bounded(&bytes, data.len()).unwrap(), data);
        assert!(gzip_decompress_bounded(&bytes, 128).is_err());
        assert!(gzip_decompress_bounded(&bytes[..bytes.len() - 1], data.len()).is_err());
        bytes.extend(gzip_compress(b"x").unwrap());
        assert!(gzip_decompress_bounded(&bytes, data.len()).is_err());
    }
}
