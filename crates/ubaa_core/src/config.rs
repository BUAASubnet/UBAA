use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use std::{fs::OpenOptions, path::Path};
pub(crate) fn validate_config_directory(dir: &Path, missing_allowed: bool) -> Result<bool> {
    match std::fs::symlink_metadata(dir) {
        Ok(metadata) if metadata.file_type().is_dir() => Ok(true),
        Err(error) if missing_allowed && error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Ok(_) | Err(_) => Err(invalid_config()),
    }
}

pub(crate) fn validate_config_target(path: &Path) -> Result<bool> {
    match std::fs::symlink_metadata(path) {
        Ok(metadata) if metadata.file_type().is_file() => Ok(true),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(false),
        Ok(_) | Err(_) => Err(invalid_config()),
    }
}

pub(crate) fn restrict_config_directory(dir: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mut options = OpenOptions::new();
        options.read(true);
        prevent_symlink_following(&mut options);
        let directory = options.open(dir).map_err(|_| invalid_config())?;
        if !directory
            .metadata()
            .map_err(|_| invalid_config())?
            .file_type()
            .is_dir()
        {
            return Err(invalid_config());
        }
        directory
            .set_permissions(std::fs::Permissions::from_mode(0o700))
            .map_err(|_| invalid_config())?;
    }
    #[cfg(windows)]
    {
        let metadata = std::fs::symlink_metadata(dir).map_err(|_| invalid_config())?;
        if !metadata.file_type().is_dir() {
            return Err(invalid_config());
        }
    }
    Ok(())
}

pub(crate) fn restrict_file_creation(options: &mut OpenOptions) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.mode(0o600);
    }
    #[cfg(not(unix))]
    let _ = options;
}

fn prevent_symlink_following(options: &mut OpenOptions) {
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt as _;
        options.custom_flags(libc::O_NOFOLLOW);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt as _;
        const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
        options.custom_flags(FILE_FLAG_OPEN_REPARSE_POINT);
    }
    #[cfg(not(any(unix, windows)))]
    let _ = options;
}
fn invalid_config() -> UbaaError {
    UbaaError::new(
        ErrorCode::InvalidInput,
        ErrorKind::Input,
        false,
        "配置目录或文件无效",
    )
}

#[cfg(test)]
mod platform_safety_tests {
    use super::*;

    #[test]
    fn 缺失配置目录不能通过权限限制() {
        let missing = std::env::temp_dir().join(format!(
            "ubaa-missing-config-directory-{}",
            std::process::id()
        ));
        assert!(restrict_config_directory(&missing).is_err());
    }
}
