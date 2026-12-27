use crate::vault::{Error, Result};
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::{
    fs::{self, File, OpenOptions, TryLockError},
    io::ErrorKind,
    path::Path,
    time::{Duration, Instant},
};

pub(crate) fn regular_file(path: &Path) -> std::io::Result<bool> {
    match path.symlink_metadata() {
        Ok(meta) if meta.is_file() => {
            #[cfg(windows)]
            {
                use std::os::windows::fs::MetadataExt;
                // Windows 的重解析点可能不是符号链接。
                if meta.file_attributes() & 0x400 != 0 {
                    return Err(ErrorKind::InvalidData.into());
                }
            }
            Ok(true)
        }
        Ok(_) => Err(ErrorKind::InvalidData.into()),
        Err(error) if error.kind() == ErrorKind::NotFound => Ok(false),
        Err(error) => Err(error),
    }
}

fn open(path: &Path) -> std::io::Result<File> {
    regular_file(path)?;
    let mut options = OpenOptions::new();
    options.create(true).read(true).write(true).truncate(false);
    #[cfg(unix)]
    options.mode(0o600);
    let file = options.open(path)?;
    #[cfg(unix)]
    file.set_permissions(fs::Permissions::from_mode(0o600))?;
    Ok(file)
}

pub(crate) fn acquire(
    root: &Path,
    limit: Duration,
    mut is_current: impl FnMut() -> bool,
) -> Result<File> {
    let start = Instant::now();
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    builder.mode(0o700);
    builder
        .recursive(true)
        .create(root)
        .map_err(|_| Error::Coordination)?;
    let file = open(&root.join("vault.lock")).map_err(|_| Error::Coordination)?;
    loop {
        if !is_current() {
            return Err(Error::Cancelled);
        }
        match file.try_lock() {
            Ok(()) if is_current() => return Ok(file),
            Ok(()) => return Err(Error::Cancelled),
            Err(TryLockError::WouldBlock) if start.elapsed() < limit => {
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(_) => return Err(Error::Coordination),
        }
    }
}
