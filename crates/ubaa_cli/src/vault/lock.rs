use crate::vault::{Error, Result};
#[cfg(unix)]
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
use std::{
    fs::{self, File, OpenOptions, TryLockError},
    io::ErrorKind,
    path::Path,
    time::{Duration, Instant},
};

#[cfg(windows)]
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

fn prevent_symlink_following(options: &mut OpenOptions) {
    #[cfg(unix)]
    {
        options.custom_flags(rustix::fs::OFlags::NOFOLLOW.bits().cast_signed());
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    #[cfg(not(any(unix, windows)))]
    let _ = options;
}

fn validate_directory(root: &Path) -> std::io::Result<()> {
    #[cfg(unix)]
    {
        let mut options = OpenOptions::new();
        options.read(true);
        prevent_symlink_following(&mut options);
        let dir = options.open(root)?;
        let meta = dir.metadata()?;
        if !meta.is_dir() {
            return Err(ErrorKind::InvalidData.into());
        }
        if meta.permissions().mode() & 0o777 != 0o700 {
            dir.set_permissions(fs::Permissions::from_mode(0o700))?;
        }
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        let meta = root.symlink_metadata()?;
        if !meta.is_dir() || meta.file_type().is_symlink() || meta.file_attributes() & 0x400 != 0 {
            return Err(ErrorKind::InvalidData.into());
        }
    }
    #[cfg(not(any(unix, windows)))]
    {
        let meta = root.symlink_metadata()?;
        if !meta.is_dir() || meta.file_type().is_symlink() {
            return Err(ErrorKind::InvalidData.into());
        }
    }
    Ok(())
}

fn open(path: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.create(true).read(true).write(true).truncate(false);
    #[cfg(unix)]
    options.mode(0o600);
    prevent_symlink_following(&mut options);
    let file = options.open(path)?;
    let meta = file.metadata()?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Err(ErrorKind::InvalidData.into());
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        if meta.file_attributes() & 0x400 != 0 {
            return Err(ErrorKind::InvalidData.into());
        }
    }
    #[cfg(unix)]
    if meta.permissions().mode() & 0o777 != 0o600 {
        file.set_permissions(fs::Permissions::from_mode(0o600))?;
    }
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
    validate_directory(root).map_err(|_| Error::Coordination)?;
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
