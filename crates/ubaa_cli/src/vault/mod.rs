//! CLI 与 MCP 共用的安全材料。只在短本机事务内访问材料，账号策略由调用方维护。

use std::{fmt, path::PathBuf, time::Duration};
use zeroize::Zeroizing;

mod json_store;
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
mod linux;
mod lock;
#[cfg(target_os = "macos")]
mod macos;
mod paths;
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
pub(crate) use paths::user_data_root;
#[cfg(test)]
mod tests;
#[cfg(windows)]
mod windows;

/// 不保存平台错误、路径、材料名或材料正文。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Error {
    Unavailable,
    InvalidInput,
    Coordination,
    Uncertain,
    Cancelled,
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::Unavailable => "系统安全存储暂不可用",
            Self::InvalidInput => "安全材料参数无效",
            Self::Coordination => "安全材料协调暂不可用",
            Self::Uncertain => "安全材料事务未完成或代次不一致，已阻止访问",
            Self::Cancelled => "已取消等待安全材料",
        })
    }
}
impl std::error::Error for Error {}

pub type Result<T> = std::result::Result<T, Error>;

trait Backend: Send + Sync {
    fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>>;
    fn write(&self, key: &str, value: &str) -> Result<()>;
    fn delete(&self, key: &str) -> Result<()>;
}

pub struct Vault {
    directory: PathBuf,
    profile: Option<String>,
    backend: Box<dyn Backend>,
}

impl Vault {
    pub(crate) fn lock_path(&self) -> PathBuf {
        self.directory.join("vault.lock")
    }

    #[must_use]
    pub(crate) fn with_profile(mut self, id: [u8; 16]) -> Self {
        self.profile = Some(format!("profile.{:032x}", u128::from_be_bytes(id)));
        self
    }

    #[doc(hidden)]
    /// 仅供测试。每个实例独立保存合成材料，事务和锁仍使用调用方提供的专用临时目录。
    ///
    /// # Errors
    /// 协调目录不是绝对路径时返回 [`Error::InvalidInput`]。
    pub fn memory(directory: impl Into<PathBuf>) -> Result<Self> {
        let directory = directory.into();
        if !directory.is_absolute() {
            return Err(Error::InvalidInput);
        }
        Ok(Self {
            directory,
            profile: None,
            backend: Box::new(json_store::Memory::default()),
        })
    }

    /// 独占材料锁，在锁内读写材料。不要在回调中重入、等待输入或访问网络。
    ///
    /// # Errors
    /// 锁超时、未完成事务、存储失败或回调失败时返回错误。
    pub fn coordinate<T>(
        &self,
        action: impl FnOnce(&mut Transaction<'_>) -> Result<T>,
    ) -> Result<T> {
        self.coordinate_while(|| true, action)
    }

    /// 等待材料锁时允许调用方检查取消和绝对期限。
    ///
    /// # Errors
    /// 除 [`Self::coordinate`] 的错误外，失去许可时返回 [`Error::Cancelled`]。
    pub fn coordinate_while<T>(
        &self,
        is_current: impl FnMut() -> bool,
        action: impl FnOnce(&mut Transaction<'_>) -> Result<T>,
    ) -> Result<T> {
        let _lock = lock::acquire(&self.directory, Duration::from_secs(5), is_current)?;
        action(&mut Transaction { vault: self })
    }
}

pub struct Transaction<'a> {
    vault: &'a Vault,
}

fn material_key(vault: &Vault, key: &str) -> Result<String> {
    if key.is_empty()
        || key.len() > 256
        || !key
            .bytes()
            .all(|c| c.is_ascii_alphanumeric() || b"._-".contains(&c))
    {
        return Err(Error::InvalidInput);
    }
    Ok(match &vault.profile {
        Some(profile) => format!("ubaa.cli.v1.{profile}.{key}"),
        None => format!("ubaa.cli.v1.{key}"),
    })
}

impl Transaction<'_> {
    /// # Errors
    /// 材料名无效、内容过长或后端不可用时失败。
    pub fn read(&self, key: &str) -> Result<Option<Zeroizing<String>>> {
        let value = self.vault.backend.read(&material_key(self.vault, key)?)?;
        if value
            .as_ref()
            .is_some_and(|raw| raw.encode_utf16().count() > 65536)
        {
            return Err(Error::Unavailable);
        }
        Ok(value)
    }

    /// # Errors
    /// 输入无效、写入失败或回读不符时失败。
    pub fn write(&mut self, key: &str, value: &str) -> Result<()> {
        if value.encode_utf16().count() > 65536 {
            return Err(Error::InvalidInput);
        }
        self.vault
            .backend
            .write(&material_key(self.vault, key)?, value)?;
        if self.read(key)?.as_ref().map(|raw| raw.as_str()) != Some(value) {
            return Err(Error::Unavailable);
        }
        Ok(())
    }

    /// # Errors
    /// 删除或回读失败时拒绝继续。
    pub fn delete(&mut self, key: &str) -> Result<()> {
        self.vault.backend.delete(&material_key(self.vault, key)?)?;
        if self.read(key)?.is_some() {
            return Err(Error::Unavailable);
        }
        Ok(())
    }
}
