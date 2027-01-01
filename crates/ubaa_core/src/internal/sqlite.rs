//! Core 持久库共用的 `SQLite` 打开参数。

use crate::cache::{CacheError, CacheResult};
use rusqlite::{Connection, OpenFlags};
use std::{fs, path::PathBuf};
use std::{path::Path, time::Duration};

pub(crate) const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

pub(crate) fn open(path: &Path, mode: OpenFlags) -> rusqlite::Result<Connection> {
    let db = Connection::open_with_flags(
        path,
        mode | OpenFlags::SQLITE_OPEN_NO_MUTEX | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    db.busy_timeout(BUSY_TIMEOUT)?;
    Ok(db)
}

pub(crate) fn open_read_only(path: &Path) -> rusqlite::Result<Connection> {
    let db = open(path, OpenFlags::SQLITE_OPEN_READ_ONLY)?;
    db.execute_batch("PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA query_only=ON;")?;
    Ok(db)
}

pub(crate) fn configure_wal(db: &Connection) -> rusqlite::Result<()> {
    db.busy_timeout(BUSY_TIMEOUT)?;
    db.execute_batch("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")?;
    configure_private_store(db)
}

pub(crate) fn configure_private_store(db: &Connection) -> rusqlite::Result<()> {
    db.execute_batch("PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA temp_store=MEMORY; PRAGMA trusted_schema=OFF;")
}

/// 保留首次创建标记，避免在已有空库上重新初始化。
pub(crate) fn private_database_path(
    root: &Path,
    account: &str,
    subdir: &str,
) -> CacheResult<(PathBuf, bool)> {
    if !root.is_absolute() || account.len() != 32 || !account.bytes().all(|b| b.is_ascii_hexdigit())
    {
        return Err(CacheError::InvalidInput);
    }
    directory(root, false)?;
    let dir = root
        .canonicalize()
        .map_err(|_| CacheError::Unavailable)?
        .join(subdir);
    let builder = fs::DirBuilder::new();
    #[cfg(unix)]
    let mut builder = builder;
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    match builder.create(&dir) {
        Ok(()) => {}
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
        Err(_) => return Err(CacheError::Unavailable),
    }
    directory(&dir, true)?;
    let path = dir.join(format!("{account}.sqlite"));
    for suffix in ["", "-journal", "-wal", "-shm"] {
        match fs::symlink_metadata(dir.join(format!("{account}.sqlite{suffix}"))) {
            Ok(meta) if !meta.is_file() || meta.file_type().is_symlink() || !private(&meta) => {
                return Err(CacheError::Unavailable);
            }
            Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
                return Err(CacheError::Unavailable);
            }
            _ => {}
        }
    }
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let created = match options.open(&path) {
        Ok(file) => {
            file.sync_all().map_err(|_| CacheError::Unavailable)?;
            true
        }
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => false,
        Err(_) => return Err(CacheError::Unavailable),
    };
    Ok((path, created))
}
fn directory(path: &Path, require_private: bool) -> CacheResult<()> {
    let meta = fs::symlink_metadata(path).map_err(|_| CacheError::Unavailable)?;
    if !meta.is_dir() || meta.file_type().is_symlink() || (require_private && !private(&meta)) {
        return Err(CacheError::Unavailable);
    }
    Ok(())
}
fn private(meta: &fs::Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        // 最低六位对应组和其他用户权限，必须全部为零。
        meta.permissions().mode().trailing_zeros() >= 6
    }
    #[cfg(not(unix))]
    {
        let _ = meta;
        true
    }
}
