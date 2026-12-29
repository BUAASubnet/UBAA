use super::{Error, Result, Session, Vault};
use std::path::{Path, PathBuf};
impl Session {
    /// # Errors
    /// 业务目录冲突、材料不可用或代次不一致时失败。
    pub async fn desktop(
        root: Option<&Path>,
        current: impl Fn() -> bool + Send + Sync + 'static,
    ) -> Result<Self> {
        let explicit = root.map(Path::to_owned);
        let (root, vault) =
            tokio::task::spawn_blocking(move || -> Result<_> { open_desktop(explicit.as_deref()) })
                .await
                .map_err(|_| Error::Material)??;
        Self::open(root, vault.into(), current).await
    }
    /// 只解析业务目录，供不需要账号材料的安装级服务使用。
    /// # Errors
    /// 资料目录不明确时拒绝选择。
    pub fn config_directory(root: Option<&Path>) -> Result<PathBuf> {
        resolve(root, std::env::var("UBAA_CONFIG_DIR").ok().as_deref())
    }
    #[must_use]
    pub fn root(&self) -> &Path {
        &self.root
    }
}
pub(super) fn open_desktop(explicit: Option<&Path>) -> Result<(PathBuf, Vault)> {
    let root = Session::config_directory(explicit)?;
    let default = default_directory()?;
    let shared = same_directory(&root, &default);
    let legacy = legacy_cli_directory()?;
    // 默认目录必须与 Flutter 一致。旧 CLI 默认目录与自定义目录保持可显式访问。
    let vault = Vault::desktop(if shared { &default } else { &root }, !shared)?;
    if shared || same_directory(&root, &legacy) {
        return Ok((root, vault));
    }
    let vault = profile(vault, &root)?;
    Ok((root, vault))
}

fn same_directory(left: &Path, right: &Path) -> bool {
    left == right
        || left
            .canonicalize()
            .is_ok_and(|actual| right.canonicalize().is_ok_and(|path| path == actual))
}

pub(super) fn profile(vault: Vault, root: &Path) -> Result<Vault> {
    use crate::vault::Error as Failure;
    use rand::TryRng;
    let id = vault.coordinate(|_| {
        let path = root.join(".ubaa-profile.v1");
        match std::fs::read(&path) {
            Ok(bytes) => bytes.try_into().map_err(|_| Failure::Uncertain),
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
                std::fs::create_dir_all(root).map_err(|_| Failure::Unavailable)?;
                let mut id = [0; 16];
                rand::rngs::SysRng
                    .try_fill_bytes(&mut id)
                    .map_err(|_| Failure::Unavailable)?;
                std::fs::write(path, id).map_err(|_| Failure::Unavailable)?;
                Ok(id)
            }
            Err(_) => Err(Failure::Unavailable),
        }
    })?;
    Ok(vault.with_profile(id))
}

pub(super) fn resolve(explicit: Option<&Path>, configured: Option<&str>) -> Result<PathBuf> {
    if let Some(root) = explicit {
        return absolute(root.to_path_buf());
    }
    if let Some(root) = configured.map(str::trim).filter(|s| !s.is_empty()) {
        return absolute(PathBuf::from(root));
    }
    default_directory()
}
fn absolute(root: PathBuf) -> Result<PathBuf> {
    if root.is_absolute() {
        Ok(root)
    } else {
        Err(Error::Material)
    }
}
fn default_directory() -> Result<PathBuf> {
    let data = data_home()?;
    #[cfg(windows)]
    return Ok(data.join("cn.edu.ubaa/UBAA/UBAA"));
    #[cfg(target_os = "macos")]
    return choose_directory(
        data.join("Library/Application Support/cn.edu.ubaa/UBAA"),
        data.join(
            "Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA",
        ),
    );
    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    return linux_directory(&data);
    #[cfg(not(any(
        windows,
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos"))
    )))]
    Err(Error::Material)
}

fn legacy_cli_directory() -> Result<PathBuf> {
    let data = data_home()?;
    #[cfg(windows)]
    return Ok(data.join("cn.edu.ubaa/ubaa-cli"));
    #[cfg(target_os = "macos")]
    return Ok(data.join("Library/Application Support/cn.edu.ubaa.cli"));
    #[cfg(all(target_os = "linux", not(target_env = "ohos")))]
    return Ok(data.join("cn.edu.ubaa.cli"));
    #[cfg(not(any(
        windows,
        target_os = "macos",
        all(target_os = "linux", not(target_env = "ohos"))
    )))]
    Err(Error::Material)
}

#[cfg(any(
    test,
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos"))
))]
fn choose_directory(current: PathBuf, legacy: PathBuf) -> Result<PathBuf> {
    let exists = |path: &Path| path.try_exists().map_err(|_| Error::Material);
    Ok(if !exists(&current)? && exists(&legacy)? {
        legacy
    } else {
        current
    })
}

#[cfg(any(test, all(target_os = "linux", not(target_env = "ohos"))))]
fn linux_directory(data: &Path) -> Result<PathBuf> {
    choose_directory(
        data.join("cn.edu.ubaa/UBAA"),
        data.join("ubaa_flutter/UBAA"),
    )
}

#[cfg(target_os = "macos")]
fn data_home() -> Result<PathBuf> {
    Ok(crate::vault::user_data_root()?)
}
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
fn data_home() -> Result<PathBuf> {
    if let Some(path) = std::env::var_os("XDG_DATA_HOME").filter(|s| !s.is_empty()) {
        absolute(path.into())
    } else {
        Ok(crate::vault::user_data_root()?)
    }
}
#[cfg(windows)]
fn data_home() -> Result<PathBuf> {
    use winsafe::{
        SHGetKnownFolderPath,
        co::{KF, KNOWNFOLDERID},
    };
    absolute(
        SHGetKnownFolderPath(&KNOWNFOLDERID::RoamingAppData, KF::DEFAULT, None)
            .map_err(|_| Error::Material)?
            .into(),
    )
}
#[cfg(not(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
    windows
)))]
fn data_home() -> Result<PathBuf> {
    Err(Error::Material)
}

#[cfg(test)]
mod tests {
    use super::{linux_directory, resolve};
    use ubaa_test_support::test_temp_dir;
    #[test]
    fn 默认资料沿用图形端并兼容旧目录() {
        let home = test_temp_dir("cli_home").unwrap();
        let data = home.join(".local/share");
        std::fs::create_dir_all(data.join("ubaa_flutter/UBAA")).unwrap();
        assert_eq!(
            linux_directory(&data).unwrap(),
            data.join("ubaa_flutter/UBAA")
        );
        std::fs::create_dir_all(data.join("cn.edu.ubaa/UBAA")).unwrap();
        assert_eq!(
            linux_directory(&data).unwrap(),
            data.join("cn.edu.ubaa/UBAA")
        );
        assert!(resolve(Some(std::path::Path::new("relative")), None).is_err());
        let configured = format!("  {}  ", data.display());
        assert_eq!(resolve(None, Some(&configured)).unwrap(), data);
    }
}
