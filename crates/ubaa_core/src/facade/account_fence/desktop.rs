//! 桌面持久化版本只撤销授权。密码、身份和可恢复标记仍由系统安全存储签发。
use super::{AccountFence, Result, UbaaError};
use std::{
    fs::{File, OpenOptions},
    io::Read,
    path::{Path, PathBuf},
    time::{Duration, Instant},
};

pub(super) struct Authority {
    pub(super) directory: PathBuf,
    lock: PathBuf,
    marker: String,
}

impl Authority {
    pub(super) fn new(directory: PathBuf, generation: u64) -> Self {
        Self {
            lock: directory.join("materials.lock"),
            directory,
            marker: format!("UBAA1:{generation}"),
        }
    }

    pub(super) fn acquire(&self, fence: &AccountFence) -> Result<File> {
        let entry = std::fs::symlink_metadata(&self.directory).map_err(conflict)?;
        if !entry.is_dir() || entry.file_type().is_symlink() {
            return Err(UbaaError::shared_account_conflict());
        }
        let file = open_regular(&self.lock)?;
        let start = Instant::now();
        while !try_shared(&file)? {
            if fence.revoked.is_cancelled() || start.elapsed() >= Duration::from_secs(5) {
                return Err(UbaaError::shared_account_conflict());
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        if fence.revoked.is_cancelled()
            || fence.epoch.load(std::sync::atomic::Ordering::Acquire) != fence.expected
            || read_small(&self.directory.join("account-generation.v1"))? != self.marker
        {
            fence.revoke();
            return Err(UbaaError::shared_account_conflict()
                .with_diagnostic("shared_account", "shared_generation_changed"));
        }
        Ok(file)
    }
}

#[track_caller]
fn conflict(_: impl std::fmt::Debug) -> UbaaError {
    UbaaError::shared_account_conflict()
}
fn open_regular(path: &Path) -> Result<File> {
    let metadata = std::fs::symlink_metadata(path).map_err(conflict)?;
    if !metadata.is_file() || metadata.file_type().is_symlink() {
        return Err(UbaaError::shared_account_conflict());
    }
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.write(true).custom_flags(0x0020_0000);
    }
    let file = options.open(path).map_err(conflict)?;
    if !file.metadata().map_err(conflict)?.is_file() {
        return Err(UbaaError::shared_account_conflict());
    }
    Ok(file)
}
fn read_small(path: &Path) -> Result<String> {
    let mut value = String::new();
    open_regular(path)?
        .take(65)
        .read_to_string(&mut value)
        .map_err(conflict)?;
    if value.len() > 64 {
        return Err(UbaaError::shared_account_conflict());
    }
    Ok(value)
}
fn try_shared(file: &File) -> Result<bool> {
    #[cfg(target_os = "android")]
    return match fs2::FileExt::try_lock_shared(file) {
        Ok(()) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::WouldBlock => Ok(false),
        Err(error) => Err(conflict(error)),
    };
    #[cfg(not(target_os = "android"))]
    match file.try_lock_shared() {
        Ok(()) => Ok(true),
        Err(std::fs::TryLockError::WouldBlock) => Ok(false),
        Err(error) => Err(conflict(error)),
    }
}
