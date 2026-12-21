use crate::vault::{Error, Result, Vault};
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
    windows,
    test
))]
use std::path::{Path, PathBuf};

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn system_home() -> Result<PathBuf> {
    use nix::unistd::{Uid, User};
    User::from_uid(Uid::effective())
        .map_err(|_| Error::Coordination)?
        .map(|user| user.dir)
        .filter(|path| path.is_absolute())
        .ok_or(Error::Coordination)
}

#[cfg(any(target_os = "macos", test))]
pub(super) fn mac_directory(home: &Path) -> Result<PathBuf> {
    Ok(mac_config(home)?.join("material_coordination_v1"))
}

#[cfg(any(target_os = "macos", test))]
fn mac_config(home: &Path) -> Result<PathBuf> {
    let legacy = home
        .join("Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA");
    let current = home.join("Library/Application Support/cn.edu.ubaa/UBAA");
    let exists = |path: &Path| path.try_exists().map_err(|_| Error::Coordination);
    let selected = match (exists(&legacy)?, exists(&current)?) {
        (true, true) => return Err(Error::Coordination),
        (false, true) => current,
        (_, false) => legacy,
    };
    Ok(selected)
}

#[cfg(target_os = "macos")]
pub(super) fn desktop() -> Result<Vault> {
    Ok(Vault {
        directory: mac_directory(&system_home()?)?,
        profile: None,
        backend: Box::new(crate::vault::macos::Keychain),
    })
}

#[cfg(any(all(target_os = "linux", not(target_env = "ohos")), test))]
pub(super) fn linux_directory(home: &Path) -> PathBuf {
    home.join(".local/share/UBAA/material_coordination_v1")
}

#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
pub(super) fn desktop() -> Result<Vault> {
    Ok(Vault {
        directory: linux_directory(&system_home()?),
        profile: None,
        backend: Box::new(crate::vault::linux::SecretService),
    })
}

#[cfg(any(windows, test))]
pub(super) fn windows_paths(local: &Path, roaming: &Path) -> (PathBuf, PathBuf) {
    // 资料目录沿用 GUI Runner.rc 的公司名和产品名，锁域固定在本机。
    (
        local.join("UBAA/material_coordination_v1"),
        roaming.join("cn.edu.ubaa/UBAA/flutter_secure_storage.dat"),
    )
}

#[cfg(windows)]
pub(super) fn desktop() -> Result<Vault> {
    use winsafe::{
        SHGetKnownFolderPath,
        co::{KF, KNOWNFOLDERID},
    };
    let folder = |id| {
        SHGetKnownFolderPath(id, KF::DEFAULT, None)
            .map(PathBuf::from)
            .map_err(|_| Error::Coordination)
    };
    let (directory, file) = windows_paths(
        &folder(&KNOWNFOLDERID::LocalAppData)?,
        &folder(&KNOWNFOLDERID::RoamingAppData)?,
    );
    if !directory.is_absolute() || !file.is_absolute() {
        return Err(Error::Coordination);
    }
    Ok(Vault {
        directory,
        profile: None,
        backend: Box::new(crate::vault::windows::Dpapi(file)),
    })
}

#[cfg(not(any(
    windows,
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
)))]
pub(super) fn desktop() -> Result<Vault> {
    Err(Error::Unavailable)
}

/// # Errors
/// 无法确定用户目录或新旧资料目录并存时拒绝选择。
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
pub fn user_data_root() -> Result<PathBuf> {
    let home = system_home()?;
    #[cfg(target_os = "macos")]
    return mac_config(&home);
    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    Ok(home.join(".local/share"))
}
