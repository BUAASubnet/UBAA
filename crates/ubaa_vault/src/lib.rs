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
#[cfg(any(test, feature = "test-support"))]
mod synthetic;
#[cfg(test)]
mod tests;
mod transaction;
#[cfg(windows)]
mod windows;

pub use transaction::{MaterialMutation, Transaction};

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
    backend: Box<dyn Backend>,
}

/// 恢复期间保留句柄，释放后其他进程才能进入恢复流程。
#[must_use]
pub struct RecoveryGuard {
    _lock: File,
}

impl Vault {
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
            backend: Box::new(json_store::Memory::default()),
        })
    }

    /// 独占材料锁，回调成功后才提交变更。不要在回调中重入、等待输入或访问网络。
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
        if transaction::pending(self)?.is_some() {
            return Err(Error::Uncertain);
        }
        transaction::run(self, None, action)
    }

    /// 仅供启动对账。干净状态返回 `None`，不调用回调。回调须先核对安全索引、
    /// 已发布代次和关联密钥，完成必要的撤销后才能返回成功。探测意图无需读取账号。
    ///
    /// # Errors
    /// 锁不可用、取消、标记异常或对账失败时拒绝提交。未完成的事务仍阻止普通访问。
    pub fn reconcile_while<T>(
        &self,
        mut is_current: impl FnMut() -> bool,
        action: impl FnOnce(&mut Transaction<'_>, MaterialMutation) -> Result<T>,
    ) -> Result<Option<T>> {
        let _lock = self.lock_materials(&mut is_current)?;
        let Some(intent) = transaction::pending(self)? else {
            return Ok(None);
        };
        transaction::run(self, Some(intent), |tx| {
            let value = action(tx, intent)?;
            if !is_current() {
                return Err(Error::Cancelled);
            }
            Ok(Some(value))
        })
    }

    fn lock_materials(&self, is_current: impl FnMut() -> bool) -> Result<File> {
        coordination::acquire(
            &self.directory,
            "materials.lock",
            Duration::from_secs(5),
            is_current,
        )
    }

    /// 先取得恢复锁，再短暂取得材料锁。网络等待期间只保留恢复锁。
    ///
    /// # Errors
    /// 等待取消、超过两分钟或无法加锁时失败。
    pub fn recovery(&self, is_current: impl FnMut() -> bool) -> Result<RecoveryGuard> {
        let lock = coordination::acquire(
            &self.directory,
            "recovery.lock",
            Duration::from_secs(120),
            is_current,
        )?;
        Ok(RecoveryGuard { _lock: lock })
    }
}
