use super::{Credential, Error, Result, materials, state::AccountState};
use crate::vault::{Error as Failure, Result as LocalResult, Transaction, Vault};
use rand::TryRng;
use std::{path::PathBuf, sync::Arc};
use zeroize::Zeroizing;

pub struct DesktopState {
    pub id: Option<String>,
    pub username: Option<String>,
    pub revision: u64,
    pub can_restore: bool,
    pub campus_preference: Option<ubaa_core::facade::CampusPreference>,
    pub mail_revision: u64,
    pub directory: PathBuf,
}

#[derive(Clone, Copy)]
pub enum AccountMaterial {
    Profiles,
    Enabled,
    Mail,
}

impl AccountMaterial {
    fn key(self, id: &str) -> String {
        let prefix = match self {
            Self::Profiles => "ai-profiles",
            Self::Enabled => "ai-enabled",
            Self::Mail => "mail-credential",
        };
        format!("{prefix}.v1.{id}")
    }
}

#[derive(Clone)]
pub struct DesktopAccounts {
    root: PathBuf,
    vault: Arc<Vault>,
}

#[derive(Debug)]
pub enum ReconcileError {
    Unavailable,
    Unrecoverable,
}

fn state(tx: &mut Transaction<'_>, index: &AccountState) -> LocalResult<DesktopState> {
    Ok(DesktopState {
        id: index.active().map(|owner| owner.data_id.clone()),
        username: index.active().map(|account| account.username.clone()),
        revision: index.revision,
        can_restore: index.can_restore,
        campus_preference: index.campus_preference,
        mail_revision: index.mail_revision,
        directory: tx.account_generation_directory(index.revision)?,
    })
}

fn checked(
    root: &std::path::Path,
    tx: &mut Transaction<'_>,
    expected: Option<u64>,
) -> LocalResult<AccountState> {
    let index = materials::load(tx, root)?.unwrap_or_default();
    if expected.is_some_and(|generation| generation != index.revision) {
        return Err(Failure::InvalidInput);
    }
    if index.revision != 0 {
        tx.account_generation_directory(index.revision)?;
    }
    Ok(index)
}

pub(super) fn save_credential(tx: &mut Transaction<'_>, value: &Credential) -> LocalResult<()> {
    if value.username.trim().is_empty() || value.password.is_empty() {
        return Err(Failure::InvalidInput);
    }
    let raw = Zeroizing::new(serde_json::to_string(value).map_err(|_| Failure::Unavailable)?);
    tx.write(materials::CREDENTIAL, &raw)
}

impl DesktopAccounts {
    #[must_use]
    pub fn new(root: PathBuf, vault: Arc<Vault>) -> Self {
        Self { root, vault }
    }

    /// # Errors
    /// 系统目录不明确时拒绝打开。
    pub fn desktop() -> Result<Self> {
        let (root, vault) = super::paths::open_desktop(None)?;
        Ok(Self::new(root, vault.into()))
    }

    #[must_use]
    pub fn config_directory(&self) -> &std::path::Path {
        &self.root
    }

    /// # Errors
    /// 启动观察器时先创建仅含公开版本的目录，无需已有登录。
    pub fn coordination_directory(&self) -> Result<PathBuf> {
        let directory = self.vault.revision_directory();
        std::fs::create_dir_all(&directory).map_err(|_| Error::Material)?;
        Ok(directory)
    }

    /// # Errors
    /// 未完成事务无法核对时阻止启动。
    pub fn reconcile(&self) -> std::result::Result<bool, ReconcileError> {
        self.vault
            .coordinate(|tx| {
                materials::load_with_recovery(tx, &self.root).map(|(_, resumed)| resumed)
            })
            .map_err(|error| {
                if error == Failure::Uncertain {
                    ReconcileError::Unrecoverable
                } else {
                    ReconcileError::Unavailable
                }
            })
    }

    /// # Errors
    /// 安全存储无法读写时不可用。
    pub fn probe(&self) -> Result<()> {
        let mut bytes = [0; 16];
        rand::rngs::SysRng
            .try_fill_bytes(&mut bytes)
            .map_err(|_| Error::Material)?;
        Ok(self.vault.coordinate(|tx| tx.probe(&hex::encode(bytes)))?)
    }

    fn update<T>(
        &self,
        expected: Option<u64>,
        action: impl FnOnce(&mut Transaction<'_>, &mut AccountState) -> LocalResult<T>,
    ) -> Result<T> {
        Ok(self.vault.coordinate(|tx| {
            let mut index = checked(&self.root, tx, expected)?;
            action(tx, &mut index)
        })?)
    }

    /// # Errors
    /// 索引损坏或已发布代次不符时拒绝绑定。
    pub fn capture(&self) -> Result<Option<DesktopState>> {
        Ok(self.vault.coordinate(|tx| {
            materials::load(tx, &self.root)?
                .map(|index| state(tx, &index))
                .transpose()
        })?)
    }

    /// # Errors
    /// 代次或登录许可已变化时不签发绑定；无法读取权威索引时返回错误。
    pub fn bind(
        &self,
        expected: u64,
        id: Option<&str>,
        username: Option<&str>,
        can_restore: bool,
    ) -> Result<Option<DesktopState>> {
        Ok(self.vault.coordinate(|tx| {
            let Some(index) = materials::load(tx, &self.root)? else {
                return Ok(None);
            };
            if index.revision != expected
                || index.can_restore != can_restore
                || index.active().map(|owner| owner.data_id.as_str()) != id
                || index.active().map(|account| account.username.as_str()) != username
            {
                return Ok(None);
            }
            state(tx, &index).map(Some)
        })?)
    }

    /// # Errors
    /// 登录期间发生切换时拒绝写入凭据和索引。代次零表示登录前没有索引。
    pub fn login(
        &self,
        expected: Option<u64>,
        username: &str,
        remember: bool,
        password: &str,
        auto_login: bool,
    ) -> Result<DesktopState> {
        self.update(expected, |tx, index| {
            materials::register(tx, &self.root, index, username)?;
            index.can_restore = remember;
            if remember && !password.is_empty() {
                save_credential(
                    tx,
                    &Credential {
                        username: username.trim().into(),
                        password: Zeroizing::new(password.into()),
                        auto_login,
                    },
                )?;
            } else if !remember
                || !materials::credential(tx)?
                    .is_some_and(|value| value.username.eq_ignore_ascii_case(username))
            {
                tx.delete(materials::CREDENTIAL)?;
            }
            materials::save(tx, index)?;
            state(tx, index)
        })
    }

    /// # Errors
    /// 旧代次不能撤销新登录。
    pub fn revoke(&self, expected: Option<u64>) -> Result<DesktopState> {
        self.update(expected, |tx, index| {
            materials::revoke(tx, index)?;
            materials::save(tx, index)?;
            state(tx, index)
        })
    }

    /// # Errors
    /// 材料不可读时失败。恢复读取同时核对代次、身份和自动登录许可。
    pub fn credential(&self, restore: Option<u64>) -> Result<Option<Credential>> {
        Ok(self.vault.coordinate(|tx| {
            let Some(expected) = restore else {
                return materials::credential(tx);
            };
            let Some(index) = materials::load(tx, &self.root)? else {
                return Ok(None);
            };
            if index.revision != expected || !index.can_restore {
                return Ok(None);
            }
            tx.account_generation_directory(expected)?;
            Ok(materials::credential(tx)?.filter(|value| {
                index
                    .active()
                    .is_some_and(|account| value.permits(&account.username))
            }))
        })?)
    }

    /// # Errors
    /// 单独修改凭据前必须成功撤销原许可。
    pub fn replace_credential(&self, value: Option<&Credential>) -> Result<()> {
        self.update(None, |tx, index| {
            if index.revision != 0 {
                materials::revoke(tx, index)?;
                materials::save(tx, index)?;
            }
            match value {
                Some(value) => save_credential(tx, value),
                None => tx.delete(materials::CREDENTIAL),
            }
        })
    }

    /// # Errors
    /// 仅清除原代次中被拒绝的同一份凭据。
    pub fn clear_rejected(&self, expected: u64, username: &str, password: &str) -> Result<bool> {
        self.update(Some(expected), |tx, _| {
            let matches = materials::credential(tx)?.is_some_and(|value| {
                value.username.trim().eq_ignore_ascii_case(username.trim())
                    && value.password.as_str() == password
            });
            if matches {
                tx.delete(materials::CREDENTIAL)?;
            }
            Ok(matches)
        })
    }

    /// # Errors
    /// 身份不符、旧密钥缺失或损坏时拒绝读取。
    pub fn cache_key(
        &self,
        id: &str,
        username: &str,
        expected: Option<u64>,
    ) -> Result<materials::Key> {
        self.update(expected, |tx, index| {
            if !index
                .active()
                .is_some_and(|owner| owner.data_id == id && owner.username == username)
            {
                return Err(Failure::InvalidInput);
            }
            materials::logout_key(tx, id)
        })
    }

    /// # Errors
    /// 代次已变化或当前账号材料不可用时失败。
    pub fn read_material(
        &self,
        expected: u64,
        slot: AccountMaterial,
    ) -> Result<Option<Zeroizing<String>>> {
        self.update(Some(expected), |tx, index| {
            let id = index
                .active()
                .map(|owner| owner.data_id.as_str())
                .ok_or(Failure::InvalidInput)?;
            tx.read(&slot.key(id))
        })
    }

    /// # Errors
    /// 在同一锁内比较原值，拒绝用过期配置覆盖其他进程的更新。
    pub fn write_material(
        &self,
        expected: u64,
        slot: AccountMaterial,
        previous: Option<&str>,
        value: Option<&str>,
    ) -> Result<()> {
        self.update(Some(expected), |tx, index| {
            let id = index
                .active()
                .map(|owner| owner.data_id.as_str())
                .ok_or(Failure::InvalidInput)?;
            let key = slot.key(id);
            if tx.read(&key)?.as_ref().map(|raw| raw.as_str()) != previous {
                return Err(Failure::InvalidInput);
            }
            if previous == value {
                return Ok(());
            }
            match (slot, value) {
                (AccountMaterial::Mail, _) => super::mail::advance(tx, index)?,
                (AccountMaterial::Enabled, Some("0" | "1"))
                | (AccountMaterial::Profiles, Some(_)) => (),
                _ => return Err(Failure::InvalidInput),
            }
            if let Some(value) = value {
                tx.write(&key, value)
            } else {
                tx.delete(&key)
            }
        })
    }

    /// # Errors
    /// 校区设置只随已核验的本机账号写入，不改变登录代次。
    pub fn save_campus(
        &self,
        expected: u64,
        value: ubaa_core::facade::CampusPreference,
        migrate: bool,
    ) -> Result<ubaa_core::facade::CampusPreference> {
        self.update(Some(expected), |tx, index| {
            index.active().ok_or(Failure::InvalidInput)?;
            if migrate && let Some(saved) = index.campus_preference {
                return Ok(saved);
            }
            index.campus_preference = Some(value);
            materials::save(tx, index)?;
            Ok(value)
        })
    }

    /// # Errors
    /// 清除本机数据时只接受原撤销代次；业务库删除失败时保留密钥。
    pub fn clear_local(&self, expected: u64, id: &str) -> Result<()> {
        self.update(Some(expected), |tx, index| {
            if index.can_restore || index.active().map(|owner| owner.data_id.as_str()) != Some(id) {
                return Err(Failure::InvalidInput);
            }
            materials::clear(tx, &self.root, index)
        })
    }
}
