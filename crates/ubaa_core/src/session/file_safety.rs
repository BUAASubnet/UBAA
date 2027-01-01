//! 会话文件与 Cookie 共用的文件系统和通用安全 helper。

use std::fs::{self, File, OpenOptions};
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};

const MAX_TEMP_FILE_ATTEMPTS: usize = 128;
static NEXT_TEMP_FILE: AtomicU64 = AtomicU64::new(0);

const LOCK_WAIT_BUDGET: Duration = Duration::from_secs(2);
const LOCK_WAIT_STEP: Duration = Duration::from_millis(10);

pub(crate) fn lock_private_file(path: &Path, shared: bool) -> Result<File> {
    let mut options = OpenOptions::new();
    options.read(true).write(true).create(true).truncate(false);
    restrict_file_creation(&mut options);
    prevent_symlink_following(&mut options);
    let file = options
        .open(path)
        .map_err(|_| session_error("无法打开跨进程锁"))?;
    validate_open_regular_file(&file, "锁文件不是普通文件", "无法检查跨进程锁")?;
    restrict_open_file(&file, "无法限制跨进程锁权限")?;
    let start = Instant::now();
    loop {
        crate::facade::operation_control::check()?;
        let attempt = if shared {
            file.try_lock_shared()
        } else {
            file.try_lock()
        };
        match attempt {
            Ok(()) => {
                crate::facade::operation_control::check()?;
                return Ok(file);
            }
            Err(fs::TryLockError::WouldBlock) if start.elapsed() < LOCK_WAIT_BUDGET => {
                std::thread::sleep(LOCK_WAIT_STEP);
            }
            Err(fs::TryLockError::WouldBlock) => return Err(UbaaError::resource_busy()),
            Err(fs::TryLockError::Error(_)) => return Err(session_error("无法取得跨进程锁")),
        }
    }
}

struct TemporaryFile {
    path: PathBuf,
    remove_on_drop: bool,
}

impl TemporaryFile {
    fn new(path: PathBuf) -> Self {
        Self {
            path,
            remove_on_drop: true,
        }
    }

    fn path(&self) -> &Path {
        &self.path
    }

    fn persisted(&mut self) {
        self.remove_on_drop = false;
    }
}

impl Drop for TemporaryFile {
    fn drop(&mut self) {
        if self.remove_on_drop {
            let _ = fs::remove_file(&self.path);
        }
    }
}

pub(crate) fn replace_private_file(parent: &Path, name: &str, body: &[u8]) -> Result<()> {
    let path = parent.join(name);
    validate_regular_file(&path, "session path is not a regular file")?;
    let (temporary, mut file) = create_temporary_file(parent, name)?;
    let mut cleanup = TemporaryFile::new(temporary);
    restrict_open_file(&file, "could not restrict session file")?;
    file.write_all(body)
        .map_err(|_| session_error("could not write session"))?;
    file.flush()
        .map_err(|_| session_error("could not flush session"))?;
    file.sync_all()
        .map_err(|_| session_error("could not sync session"))?;
    drop(file);
    validate_regular_file(&path, "session path is not a regular file")?;
    fs::rename(cleanup.path(), path).map_err(|_| session_error("could not replace session"))?;
    cleanup.persisted();
    sync_directory(parent)
}

pub(super) fn create_temporary_file(parent: &Path, file_name: &str) -> Result<(PathBuf, File)> {
    for _ in 0..MAX_TEMP_FILE_ATTEMPTS {
        let sequence = NEXT_TEMP_FILE.fetch_add(1, Ordering::Relaxed);
        let path = parent.join(format!(
            ".{file_name}.{}.{sequence}.tmp",
            std::process::id()
        ));
        let mut options = OpenOptions::new();
        options.write(true).create_new(true);
        restrict_file_creation(&mut options);
        prevent_symlink_following(&mut options);
        match options.open(&path) {
            Ok(file) => return Ok((path, file)),
            Err(error) if error.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(_) => return Err(session_error("could not create temporary session file")),
        }
    }
    Err(session_error("could not allocate temporary session file"))
}

pub(crate) fn validate_directory(path: &Path) -> Result<()> {
    let metadata = fs::symlink_metadata(path)
        .map_err(|_| session_error("could not inspect config directory"))?;
    if metadata.file_type().is_symlink() || !metadata.is_dir() {
        return Err(session_error("config path is not a directory"));
    }
    Ok(())
}

pub(crate) fn validate_regular_file(path: &Path, message: &'static str) -> Result<bool> {
    match fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_symlink() || !metadata.is_file() => {
            Err(session_error(message))
        }
        Ok(_) => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Err(_) => Err(session_error("could not inspect session file")),
    }
}

pub(crate) fn open_existing_session_file(path: &Path) -> Result<Option<File>> {
    let mut options = OpenOptions::new();
    options.read(true);
    prevent_symlink_following(&mut options);
    match options.open(path) {
        Ok(file) => {
            validate_open_regular_file(
                &file,
                "session path is not a regular file",
                "could not inspect session",
            )?;
            Ok(Some(file))
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(_) => {
            validate_regular_file(path, "session path is not a regular file")?;
            Err(session_error("could not read session"))
        }
    }
}

pub(super) fn validate_open_regular_file(
    file: &File,
    type_message: &'static str,
    inspect_message: &'static str,
) -> Result<()> {
    let metadata = file
        .metadata()
        .map_err(|_| session_error(inspect_message))?;
    if metadata.file_type().is_symlink() || !metadata.is_file() {
        return Err(session_error(type_message));
    }
    Ok(())
}

pub(super) fn prevent_symlink_following(options: &mut OpenOptions) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt as _;
        // Rust 1.95 标准库在不跟随链接打开文件时使用此 Win32 标志。
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    #[cfg(not(any(unix, windows)))]
    let _ = options;
}

pub(crate) fn sync_directory(path: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        let mut options = OpenOptions::new();
        options.read(true);
        prevent_symlink_following(&mut options);
        let directory = options
            .open(path)
            .map_err(|_| session_error("could not sync config directory"))?;
        if !directory
            .metadata()
            .map_err(|_| session_error("could not sync config directory"))?
            .is_dir()
        {
            return Err(session_error("could not sync config directory"));
        }
        directory
            .sync_all()
            .map_err(|_| session_error("could not sync config directory"))?;
    }
    #[cfg(windows)]
    {
        let metadata = fs::symlink_metadata(path)
            .map_err(|_| session_error("could not sync config directory"))?;
        if metadata.file_type().is_symlink() || !metadata.file_type().is_dir() {
            return Err(session_error("could not sync config directory"));
        }
    }
    Ok(())
}

pub(super) fn header_values<'a>(
    headers: &'a std::collections::BTreeMap<String, Vec<String>>,
    name: &str,
) -> impl Iterator<Item = &'a str> {
    headers
        .iter()
        .filter(move |(key, _)| key.eq_ignore_ascii_case(name))
        .flat_map(|(_, values)| values.iter().map(String::as_str))
}

pub(super) fn unix_seconds(time: SystemTime) -> Result<i64> {
    time.duration_since(UNIX_EPOCH)
        .map(|duration| i64::try_from(duration.as_secs()).unwrap_or(i64::MAX))
        .map_err(|_| session_error("system clock is before Unix epoch"))
}

#[track_caller]
pub(crate) fn session_error(message: impl Into<String>) -> UbaaError {
    UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        false,
        message,
    )
}

pub(crate) fn restrict_directory(path: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut options = OpenOptions::new();
        options.read(true);
        prevent_symlink_following(&mut options);
        let directory = options
            .open(path)
            .map_err(|_| session_error("无法打开私有目录"))?;
        let mode = directory
            .metadata()
            .map_err(|_| session_error("could not restrict config directory"))?
            .permissions()
            .mode()
            & 0o777;
        if mode != 0o700 {
            directory
                .set_permissions(fs::Permissions::from_mode(0o700))
                .map_err(|_| session_error("could not restrict config directory"))?;
        }
    }
    #[cfg(windows)]
    {
        let metadata = fs::symlink_metadata(path)
            .map_err(|_| session_error("could not restrict config directory"))?;
        if !metadata.file_type().is_dir() {
            return Err(session_error("could not restrict config directory"));
        }
    }
    Ok(())
}

pub(super) fn restrict_file_creation(options: &mut OpenOptions) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    #[cfg(not(unix))]
    let _ = options;
}

pub(crate) fn restrict_open_file(file: &File, message: &'static str) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = file
            .metadata()
            .map_err(|_| session_error(message))?
            .permissions()
            .mode()
            & 0o777;
        if mode != 0o600 {
            file.set_permissions(fs::Permissions::from_mode(0o600))
                .map_err(|_| session_error(message))?;
        }
    }
    #[cfg(windows)]
    {
        let metadata = file.metadata().map_err(|_| session_error(message))?;
        if metadata.file_type().is_symlink() || !metadata.is_file() {
            return Err(session_error(message));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 缺失会话目录不能通过限制与同步门禁() {
        let missing = std::env::temp_dir().join(format!(
            "ubaa-missing-session-directory-{}",
            std::process::id()
        ));
        assert!(restrict_directory(&missing).is_err());
        assert!(sync_directory(&missing).is_err());
    }
}
