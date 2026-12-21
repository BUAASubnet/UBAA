//! 桌面命令与 GUI 共用的安全材料。只在短本机事务内访问材料，账号策略由调用方维护。

use std::{fmt, fs::File, path::PathBuf, time::Duration};
use zeroize::Zeroizing;

mod coordination;
#[cfg(any(
    windows,
    all(target_os = "linux", not(target_env = "ohos")),
    test,
    feature = "test-support"
))]
mod json_store;
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
mod linux;
#[cfg(target_os = "macos")]
mod macos;
mod paths;
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
pub use paths::user_data_root;
mod materials;
#[cfg(any(test, feature = "test-support"))]
mod synthetic;
#[cfg(test)]
mod tests;
#[cfg(windows)]
mod windows;

pub use materials::Transaction;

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
    #[must_use]
    pub fn with_profile(mut self, id: [u8; 16]) -> Self {
        self.profile = Some(format!("profile.{:032x}", u128::from_be_bytes(id)));
        self
    }

    fn revision_directory(&self) -> PathBuf {
        match &self.profile {
            Some(profile) => self.directory.join(profile),
            None => self.directory.clone(),
        }
    }

    /// 只解析当前系统用户的路径，不探测或改写材料。
    ///
    /// # Errors
    /// 目录不明确、系统不支持或无法取得当前用户目录时失败。
    pub fn desktop() -> Result<Self> {
        paths::desktop()
    }

    /// 仅供测试。每个实例独立保存合成材料，事务和锁仍使用调用方提供的专用临时目录。
    ///
    /// # Errors
    /// 协调目录不是绝对路径时返回 [`Error::InvalidInput`]。
    #[cfg(any(test, feature = "test-support"))]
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
        let _lock = self.lock_materials(is_current)?;
        match coordination::read(&self.directory.join("transaction.v1"))?.as_deref() {
            None | Some("UBAA1:C") => action(&mut Transaction { vault: self }),
            Some(_) => Err(Error::Uncertain),
        }
    }

    fn lock_materials(&self, is_current: impl FnMut() -> bool) -> Result<File> {
        coordination::acquire(
            &self.directory,
            "materials.lock",
            Duration::from_secs(5),
            is_current,
        )
    }
}
