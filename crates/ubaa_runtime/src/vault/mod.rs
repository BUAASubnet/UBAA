//! 桌面 UI、CLI 与 MCP 共用的安全材料。只在短本机事务内访问材料，账号策略由调用方维护。

use std::{fmt, path::PathBuf, time::Duration};
use zeroize::Zeroizing;

mod json_store;
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
mod linux;
mod lock;
mod materials;
pub use materials::Transaction;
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
    cli_layout: bool,
    backend: Box<dyn Backend>,
}

impl Vault {
    pub(crate) fn revision_directory(&self) -> PathBuf {
        self.profile
            .as_ref()
            .map_or_else(|| self.directory.clone(), |p| self.directory.join(p))
    }

    #[must_use]
    pub(crate) fn with_profile(mut self, id: [u8; 16]) -> Self {
        self.profile = Some(format!("profile.{:032x}", u128::from_be_bytes(id)));
        self
    }

    // 无账号信息的刷新提示。未启动 UI 时无需创建目录，提示失败不改变命令的真实结果。
    pub(crate) fn notify_change(&self) {
        let path = self.revision_directory().join("changes.v1");
        if lock::regular_file(&path).is_ok()
            && let Ok(file) = std::fs::File::options()
                .write(true)
                .create(true)
                .truncate(false)
                .open(path)
        {
            let _ = file.set_modified(std::time::SystemTime::now());
        }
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
            cli_layout: false,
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
        mut is_current: impl FnMut() -> bool,
        action: impl FnOnce(&mut Transaction<'_>) -> Result<T>,
    ) -> Result<T> {
        let limit = Duration::from_secs(5);
        let _lock = lock::acquire(&self.directory, "materials.lock", limit, &mut is_current)?;
        // 后端文件由全局锁协调；Core 在具体资料的代次目录领取共享锁，不猜测目录结构。
        let _profile_lock = self
            .profile
            .as_ref()
            .map(|_| {
                lock::acquire(
                    &self.revision_directory(),
                    "materials.lock",
                    limit,
                    is_current,
                )
            })
            .transpose()?;
        action(&mut Transaction { vault: self })
    }
}
