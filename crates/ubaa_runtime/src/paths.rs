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
    let vault = Vault::desktop()?;
    if root == default
        || root
            .canonicalize()
            .is_ok_and(|actual| default.canonicalize().is_ok_and(|path| path == actual))
    {
        return Ok((root, vault));
    }
    let vault = profile(vault, &root)?;
    Ok((root, vault))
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
        return std::path::absolute(root).map_err(|_| Error::Material);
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
#[cfg(target_os = "macos")]
fn default_directory() -> Result<PathBuf> {
    Ok(crate::vault::user_data_root()?)
}
#[cfg(all(target_os = "linux", not(target_env = "ohos")))]
fn default_directory() -> Result<PathBuf> {
    let data = if let Some(path) = std::env::var_os("XDG_DATA_HOME").filter(|s| !s.is_empty()) {
        absolute(path.into())?
    } else {
        crate::vault::user_data_root()?
    };
    Ok(linux_directory(&data))
}
#[cfg(any(test, all(target_os = "linux", not(target_env = "ohos"))))]
fn linux_directory(data: &Path) -> PathBuf {
    let current = data.join("cn.edu.ubaa");
    let legacy = data.join("ubaa_flutter");
    let app = if !current.is_dir() && legacy.is_dir() {
        legacy
    } else {
        current
    };
    app.join("UBAA")
}
#[cfg(windows)]
fn default_directory() -> Result<PathBuf> {
    use winsafe::{
        SHGetKnownFolderPath,
        co::{KF, KNOWNFOLDERID},
    };
    let roaming = SHGetKnownFolderPath(&KNOWNFOLDERID::RoamingAppData, KF::DEFAULT, None)
        .map_err(|_| Error::Material)?;
    absolute(PathBuf::from(roaming).join("cn.edu.ubaa/UBAA/UBAA"))
}
#[cfg(not(any(
    target_os = "macos",
    all(target_os = "linux", not(target_env = "ohos")),
    windows
)))]
fn default_directory() -> Result<PathBuf> {
    Err(Error::Material)
}

#[cfg(test)]
mod tests {
    use super::{linux_directory, resolve};
    use ubaa_test_support::test_temp_dir;
    #[test]
    fn 默认目录沿用桌面旧安装和现行目录选择() {
        let home = test_temp_dir("runtime_home").unwrap();
        let data = home.join(".local/share");
        assert_eq!(linux_directory(&data), data.join("cn.edu.ubaa/UBAA"));
        std::fs::create_dir_all(data.join("ubaa_flutter")).unwrap();
        assert_eq!(linux_directory(&data), data.join("ubaa_flutter/UBAA"));
        std::fs::create_dir_all(data.join("cn.edu.ubaa")).unwrap();
        assert_eq!(linux_directory(&data), data.join("cn.edu.ubaa/UBAA"));
        let configured = format!("  {}  ", data.display());
        assert_eq!(resolve(None, Some(&configured)).unwrap(), data);
    }
}
