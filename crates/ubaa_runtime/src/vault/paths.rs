use crate::vault::{Error, Result, Vault};
#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
))]
use std::path::PathBuf;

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

#[cfg(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
pub(crate) fn user_data_root() -> Result<PathBuf> {
    let home = system_home()?;
    #[cfg(target_os = "macos")]
    return Ok(home);
    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    Ok(home.join(".local/share"))
}

impl Vault {
    pub(crate) fn desktop(root: &std::path::Path, cli_layout: bool) -> Result<Self> {
        if !root.is_absolute() {
            return Err(Error::InvalidInput);
        }
        #[cfg(target_os = "macos")]
        let backend = Box::new(super::macos::Keychain::new(cli_layout));
        #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
        let backend = Box::new(super::linux::SecretService { cli_layout });
        #[cfg(windows)]
        let backend = Box::new(super::windows::Dpapi(if cli_layout {
            root.join("vault.dpapi")
        } else {
            root.parent()
                .ok_or(Error::InvalidInput)?
                .join("flutter_secure_storage.dat")
        }));
        // Secret Service 的同一条目不随 XDG_DATA_HOME 改变。不同启动环境必须使用同一把锁。
        #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
        let directory = user_data_root()?.join(if cli_layout {
            "cn.edu.ubaa.cli"
        } else {
            "UBAA/material_coordination_v2"
        });
        #[cfg(any(target_os = "macos", windows))]
        let directory = if cli_layout {
            root.to_owned()
        } else {
            root.join("material_coordination_v2")
        };
        #[cfg(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        ))]
        return Ok(Self {
            directory,
            cli_layout,
            profile: None,
            backend,
        });
        #[cfg(not(any(
            target_os = "macos",
            windows,
            all(target_os = "linux", not(target_env = "ohos"))
        )))]
        Err(Error::Unavailable)
    }
}
