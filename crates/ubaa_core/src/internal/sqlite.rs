//! Core 持久库共用的 `SQLite` 打开参数。

use crate::cache::{CacheError, CacheResult};
use rusqlite::{Connection, OpenFlags};
use std::fs;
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
    // 并发首开时，切换日志模式的锁升级可能直接返回 BUSY，未经过 busy_timeout。
    let start = std::time::Instant::now();
    loop {
        match db.execute_batch("PRAGMA journal_mode=WAL;") {
            Err(e)
                if e.sqlite_error_code() == Some(rusqlite::ErrorCode::DatabaseBusy)
                    && start.elapsed() < BUSY_TIMEOUT =>
            {
                std::thread::yield_now();
            }
            result => break result?,
        }
    }
    db.execute_batch("PRAGMA foreign_keys=ON;")?;
    configure_private_store(db)
}

pub(crate) fn configure_private_store(db: &Connection) -> rusqlite::Result<()> {
    db.execute_batch("PRAGMA synchronous=FULL; PRAGMA secure_delete=ON; PRAGMA temp_store=MEMORY; PRAGMA trusted_schema=OFF;")
}

pub(crate) fn paths(root: &Path, account: &str) -> CacheResult<crate::account::AccountPaths> {
    let id = crate::account::AccountId::parse(account).map_err(|_| CacheError::InvalidInput)?;
    if !root.is_absolute() {
        return Err(CacheError::InvalidInput);
    }
    if fs::symlink_metadata(root).is_ok_and(|m| m.file_type().is_symlink()) {
        return Err(CacheError::Unavailable);
    }
    fs::create_dir_all(root).map_err(|_| CacheError::Unavailable)?;
    Ok(crate::account::AccountPaths::new(
        root.canonicalize().map_err(|_| CacheError::Unavailable)?,
        id,
    ))
}
pub(crate) fn private_file(paths: &crate::account::AccountPaths, path: &Path) -> CacheResult<()> {
    paths
        .ensure_account_dir()
        .map_err(|_| CacheError::Unavailable)?;
    for suffix in ["", "-journal", "-wal", "-shm"] {
        match fs::symlink_metadata({
            let mut name = path.as_os_str().to_owned();
            name.push(suffix);
            name
        }) {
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
    match options.open(path) {
        Ok(file) => file.sync_all().map_err(|_| CacheError::Unavailable),
        Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => Ok(()),
        Err(_) => Err(CacheError::Unavailable),
    }
}

pub(crate) fn needs_schema(tx: &rusqlite::Transaction<'_>, expected: i64) -> CacheResult<bool> {
    let version: i64 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if version == expected {
        return Ok(false);
    }
    if version == 0
        && !tx
            .prepare("SELECT 1 FROM sqlite_schema WHERE type='table'")?
            .exists([])?
    {
        return Ok(true);
    }
    Err(CacheError::UnsupportedVersion)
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
