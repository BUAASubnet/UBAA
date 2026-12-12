use super::SyncError;
use rand::{TryRng, rngs::SysRng};
use std::fmt::Write;
use zeroize::Zeroizing;

/// 独立于账号缓存和模型凭据的 256 位随机密钥。不序列化、不打印、不写文件。
pub struct SyncKey(pub(super) Zeroizing<[u8; 32]>);
impl SyncKey {
    /// 仅用于首次启用。宿主将密钥保存在本账号的系统安全存储中。
    /// # Errors
    /// 系统随机源不可用。
    pub fn generate() -> Result<Self, SyncError> {
        let mut bytes = Zeroizing::new([0; 32]);
        SysRng
            .try_fill_bytes(&mut *bytes)
            .map_err(|_| SyncError::Local)?;
        Ok(Self(bytes))
    }
    /// 从本机安全存储读回。
    #[must_use]
    pub fn from_secure_storage(bytes: Zeroizing<[u8; 32]>) -> Self {
        Self(bytes)
    }
    /// 仅交给宿主系统安全存储。
    #[must_use]
    pub fn for_secure_storage(&self) -> &[u8; 32] {
        &self.0
    }
    /// 仅在用户主动申请转移密钥时展示，不能写入历史、日志或云盘。
    #[must_use]
    pub fn recovery_code(&self) -> Zeroizing<String> {
        let mut code = Zeroizing::new(String::with_capacity(64));
        for b in self.0.iter() {
            let _ = write!(code, "{b:02x}");
        }
        code
    }
    /// 恢复码包含完整密钥。另一设备须通过快照认证后再保存。
    /// # Errors
    /// 恢复码长度或编码不合法。
    pub fn recover(code: &str) -> Result<Self, SyncError> {
        let code = code.trim();
        if code.len() != 64 || !code.bytes().all(|b| b.is_ascii_hexdigit()) {
            return Err(SyncError::InvalidKey);
        }
        let mut key = Zeroizing::new([0; 32]);
        for (i, byte) in key.iter_mut().enumerate() {
            *byte = u8::from_str_radix(&code[2 * i..2 * i + 2], 16)
                .map_err(|_| SyncError::InvalidKey)?;
        }
        Ok(Self(key))
    }
}
