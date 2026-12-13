use super::{Error, Result, Session, Vault};
use std::path::{Path, PathBuf};
impl Session {
    /// 显式资料目录只覆盖业务库，系统材料始终从固定用户域打开。
    /// # Errors
    /// 业务目录冲突、材料不可用或代次不一致时失败。
    pub async fn desktop(
        root: Option<&Path>,
        current: impl Fn() -> bool + Send + Sync + 'static,
    ) -> Result<Self> {
        let root = Self::config_directory(root)?;
        Self::open(root, Vault::desktop()?.into(), current).await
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
#[cfg(any(target_os = "linux", target_os = "macos"))]
fn home() -> Result<PathBuf> {
    use nix::unistd::{Uid, User};
    absolute(
        User::from_uid(Uid::effective())
            .map_err(|_| Error::Material)?
            .ok_or(Error::Material)?
            .dir,
    )
}
#[cfg(target_os = "macos")]
fn default_directory() -> Result<PathBuf> {
    mac_directory(&home()?)
}
#[cfg(any(test, target_os = "macos"))]
fn mac_directory(home: &Path) -> Result<PathBuf> {
    let legacy = home
        .join("Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA");
    let current = home.join("Library/Application Support/cn.edu.ubaa/UBAA");
    let exists = |path: &Path| path.try_exists().map_err(|_| Error::Material);
    match (exists(&legacy)?, exists(&current)?) {
        (true, true) => Err(Error::Material),
        (false, true) => Ok(current),
        (_, false) => Ok(legacy),
    }
}
#[cfg(target_os = "linux")]
fn default_directory() -> Result<PathBuf> {
    let data = if let Some(path) = std::env::var_os("XDG_DATA_HOME").filter(|s| !s.is_empty()) {
        absolute(path.into())?
    } else {
        home()?.join(".local/share")
    };
    Ok(linux_directory(&data))
}
#[cfg(any(test, target_os = "linux"))]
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
#[cfg(not(any(target_os = "macos", target_os = "linux", windows)))]
fn default_directory() -> Result<PathBuf> {
    Err(Error::Material)
}

#[cfg(test)]
mod tests {
    use super::{linux_directory, mac_directory, resolve};
    use ubaa_test_support::test_temp_dir;
    #[test]
    fn 默认目录沿用桌面旧安装和现行目录选择() {
        let home = test_temp_dir("runtime_home").unwrap();
        let legacy = home.join(
            "Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA",
        );
        let current = home.join("Library/Application Support/cn.edu.ubaa/UBAA");
        assert_eq!(mac_directory(&home).unwrap(), legacy);
        std::fs::create_dir_all(&current).unwrap();
        assert_eq!(mac_directory(&home).unwrap(), current);
        std::fs::create_dir_all(&legacy).unwrap();
        assert!(mac_directory(&home).is_err());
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
