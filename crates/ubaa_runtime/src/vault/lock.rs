use crate::vault::{Error, Result};
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::{
    fs::{self, File, OpenOptions, TryLockError},
    io::{ErrorKind, Read, Write},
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

fn open(path: &Path, truncate: bool) -> std::io::Result<File> {
    regular_file(path)?;
    let mut options = OpenOptions::new();
    options
        .create(true)
        .read(true)
        .write(true)
        .truncate(truncate);
    #[cfg(unix)]
    options.mode(0o600);
    let file = options.open(path)?;
    #[cfg(unix)]
    file.set_permissions(fs::Permissions::from_mode(0o600))?;
    Ok(file)
}

pub(crate) fn acquire(
    root: &Path,
    name: &str,
    limit: Duration,
    mut is_current: impl FnMut() -> bool,
) -> Result<File> {
    let start = Instant::now();
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    builder.mode(0o700);
    builder.create(root).map_err(|_| Error::Coordination)?;
    // 与 Core 的共享锁相同：Unix 使用 flock，Windows 范围覆盖 Dart 锁定的首字节。
    let file = open(&root.join(name), false).map_err(|_| Error::Coordination)?;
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

pub(crate) fn read(path: &Path) -> Result<Option<String>> {
    if !regular_file(path).map_err(|_| Error::Uncertain)? {
        return Ok(None);
    }
    let mut marker = String::new();
    File::open(path)
        .and_then(|file| file.take(65).read_to_string(&mut marker))
        .map_err(|_| Error::Uncertain)?;
    if marker.len() > 64 {
        return Err(Error::Uncertain);
    }
    Ok(Some(marker))
}

pub(crate) fn persist(path: &Path, marker: &str) -> Result<()> {
    open(path, true)
        .and_then(|mut file| {
            file.write_all(marker.as_bytes())?;
            file.sync_all()
        })
        .map_err(|_| Error::Uncertain)
}
