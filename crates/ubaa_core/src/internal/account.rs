//! 账号标识和账号私有目录。

use crate::error::{Result, UbaaError};
use crate::session::file_safety::{restrict_directory, session_error, validate_directory};
use serde::{Deserialize, Serialize};
use std::{
    fmt, fs,
    path::{Path, PathBuf},
};

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize)]
#[serde(transparent)]
pub struct AccountId(String);
impl AccountId {
    /// # Errors
    /// 仅接受 32 位小写十六进制标识。
    pub fn parse(value: &str) -> Result<Self> {
        if value.len() != 32
            || !value
                .bytes()
                .all(|b| b.is_ascii_digit() || matches!(b, b'a'..=b'f'))
        {
            return Err(UbaaError::invalid_input("账号标识无效"));
        }
        Ok(Self(value.to_owned()))
    }
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}
impl fmt::Display for AccountId {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(self.as_str())
    }
}
impl<'de> Deserialize<'de> for AccountId {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> std::result::Result<Self, D::Error> {
        Self::parse(&String::deserialize(d)?).map_err(serde::de::Error::custom)
    }
}

#[derive(Clone, Debug)]
pub struct AccountPaths {
    root: PathBuf,
    id: AccountId,
}
impl AccountPaths {
    pub fn new(root: impl AsRef<Path>, id: AccountId) -> Self {
        Self {
            root: root.as_ref().to_owned(),
            id,
        }
    }
    #[must_use]
    pub const fn account_id(&self) -> &AccountId {
        &self.id
    }
    #[must_use]
    pub fn account_dir(&self) -> PathBuf {
        self.root.join("accounts").join(self.id.as_str())
    }
    #[must_use]
    pub fn session_file(&self) -> PathBuf {
        self.account_dir().join("session.enc")
    }
    #[must_use]
    pub fn cache_db(&self) -> PathBuf {
        self.account_dir().join("cache.sqlite")
    }
    #[must_use]
    pub fn user_db(&self) -> PathBuf {
        self.account_dir().join("user.sqlite")
    }
    #[must_use]
    pub fn ai_db(&self) -> PathBuf {
        self.account_dir().join("ai.sqlite")
    }
    #[must_use]
    pub fn agenda_sync_dir(&self) -> PathBuf {
        self.account_dir().join("agenda_sync")
    }
    #[must_use]
    pub fn notification_grant_file(&self) -> PathBuf {
        self.account_dir().join("notification-grant.enc")
    }
    #[must_use]
    pub fn notification_grant_lock(&self) -> PathBuf {
        self.account_dir().join(".notification-grant.lock")
    }
    #[must_use]
    pub fn notifications_db(&self) -> PathBuf {
        self.account_dir().join("notifications.sqlite")
    }

    /// # Errors
    /// 配置目录或账号目录含链接、无法创建或设置私有权限时失败。
    pub fn ensure_account_dir(&self) -> Result<()> {
        if !self.root.is_absolute() {
            return Err(session_error("配置目录必须是绝对路径"));
        }
        fs::create_dir_all(&self.root).map_err(|_| session_error("无法创建配置目录"))?;
        validate_directory(&self.root)?;
        for dir in [self.root.join("accounts"), self.account_dir()] {
            let builder = fs::DirBuilder::new();
            #[cfg(unix)]
            let builder = {
                use std::os::unix::fs::DirBuilderExt;
                let mut builder = builder;
                builder.mode(0o700);
                builder
            };
            if let Err(e) = builder.create(&dir)
                && e.kind() != std::io::ErrorKind::AlreadyExists
            {
                return Err(session_error("无法创建账号目录"));
            }
            validate_directory(&dir)?;
            restrict_directory(&dir)?;
        }
        Ok(())
    }
    pub(crate) fn exists(&self) -> Result<bool> {
        if !self.root.is_absolute() {
            return Err(session_error("配置目录必须是绝对路径"));
        }
        for path in [&self.root, &self.root.join("accounts"), &self.account_dir()] {
            if !crate::config::validate_config_directory(path, true)? {
                return Ok(false);
            }
        }
        Ok(true)
    }
}
/// 调用方先停止账号任务并关闭账号的全部数据库与会话句柄。
/// # Errors
/// 账号目录不安全或删除失败。
pub fn clear_account_directory(paths: &AccountPaths) -> Result<()> {
    if paths.exists()? {
        fs::remove_dir_all(paths.account_dir()).map_err(|_| session_error("无法删除账号目录"))?;
    }
    Ok(())
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn 标识只接受定长小写十六进制且反序列化执行同一校验() {
        for bad in [
            "",
            "a",
            "0123456789abcdef0123456789abcdef0",
            "0123456789abcdef0123456789abcdeF",
            "0123456789abcdef0123456789abcdeg",
            "../3456789abcdef0123456789abcdef",
        ] {
            assert!(AccountId::parse(bad).is_err());
            assert!(serde_json::from_str::<AccountId>(&format!("{bad:?}")).is_err());
        }
        let name = "0123456789abcdef0123456789abcdef";
        let id = AccountId::parse(name).unwrap();
        assert_eq!(id.to_string(), name);
        assert_eq!(
            serde_json::from_value::<AccountId>(serde_json::to_value(&id).unwrap()).unwrap(),
            id
        );
        let relative = AccountPaths::new("relative/root", id.clone());
        assert!(relative.ensure_account_dir().is_err());
        assert!(relative.exists().is_err());
        let root = ubaa_test_support::test_temp_dir("account").unwrap();
        let paths = AccountPaths::new(&root, id);
        paths.ensure_account_dir().unwrap();
        assert_eq!(
            paths.session_file(),
            root.join("accounts").join(name).join("session.enc")
        );
        #[cfg(unix)]
        {
            use std::os::unix::fs::{PermissionsExt, symlink};
            assert_eq!(
                paths.account_dir().metadata().unwrap().permissions().mode() & 0o777,
                0o700
            );
            std::fs::remove_dir(paths.account_dir()).unwrap();
            symlink(&root, paths.account_dir()).unwrap();
            assert!(paths.ensure_account_dir().is_err());
        }
    }
}
