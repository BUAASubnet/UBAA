//! 命令账号、缓存和会话生命周期。
mod cache;
mod mail;
mod materials;
mod paths;
mod recovery;
mod state;
mod sync;
#[cfg(test)]
mod tests;

use crate::vault::{Transaction, Vault};
use state::{AccountState, Owner};
use std::{path::PathBuf, sync::Arc};
use ubaa_core::facade::{
    AccountFence, CacheError, InteractiveLoginHandle, SecretValue, UbaaClient, UbaaError,
};

/// 只携带稳定分类，不转发平台存储或反序列化错误的正文。
#[derive(Debug)]
pub enum Error {
    Material,
    Conflict,
    MissingKey,
    MissingCache,
    Cache(CacheError),
    Client(UbaaError),
}
impl From<CacheError> for Error {
    fn from(error: CacheError) -> Self {
        Self::Cache(error)
    }
}
impl From<UbaaError> for Error {
    fn from(error: UbaaError) -> Self {
        Self::Client(error)
    }
}
impl From<crate::vault::Error> for Error {
    fn from(error: crate::vault::Error) -> Self {
        if error == crate::vault::Error::InvalidInput {
            Self::Conflict
        } else {
            Self::Material
        }
    }
}
pub(crate) type Result<T> = std::result::Result<T, Error>;

#[derive(Clone)]
struct Snapshot {
    owner: Option<Owner>,
    revision: u64,
    mail_revision: u64,
    campus_preference: Option<ubaa_core::facade::CampusPreference>,
    guard: AccountFence,
}
impl Snapshot {
    fn new(index: &AccountState) -> Self {
        Self {
            owner: index.owner.clone(),
            revision: index.revision,
            mail_revision: index.mail_revision,
            campus_preference: index.campus_preference,
            guard: AccountFence::new(index.revision).with_session_retention(index.can_restore),
        }
    }
    fn matches(&self, index: &AccountState) -> bool {
        self.revision == index.revision
            && self.guard.retains_session() == index.can_restore
            && self.owner == index.owner.clone()
    }
    fn account(&self) -> Result<&Owner> {
        self.owner.as_ref().ok_or(Error::Conflict)
    }
}

/// 一次命令持有一个固定快照。只有显式登录和退出能替换它。
#[derive(Clone)]
pub struct Session {
    root: PathBuf,
    vault: Arc<Vault>,
    current: Arc<dyn Fn() -> bool + Send + Sync>,
    snapshot: Option<Snapshot>,
}
impl Session {
    /// 在独立阻塞线程完成启动对账及权威索引读取。
    /// # Errors
    /// 事务未完成、代次冲突、取消或系统存储不可用时拒绝打开。
    pub async fn open(
        root: PathBuf,
        vault: Arc<Vault>,
        current: impl Fn() -> bool + Send + Sync + 'static,
    ) -> Result<Self> {
        let mut session = Self {
            root,
            vault,
            current: Arc::new(current),
            snapshot: None,
        };
        tokio::task::spawn_blocking(move || {
            let current = || (session.current)();
            session.snapshot = session.vault.coordinate_while(current, |tx| {
                Ok(materials::load(tx, &session.root)?
                    .as_ref()
                    .map(Snapshot::new))
            })?;
            Ok(session)
        })
        .await
        .map_err(|_| Error::Material)?
    }
    #[must_use]
    pub fn guard(&self) -> Option<AccountFence> {
        self.snapshot.as_ref().map(|s| s.guard.clone())
    }
    #[must_use]
    pub fn username(&self) -> Option<&str> {
        self.snapshot
            .as_ref()?
            .owner
            .as_ref()
            .map(|a| a.username.as_str())
    }
    #[must_use]
    pub fn can_restore(&self) -> bool {
        self.snapshot
            .as_ref()
            .is_some_and(|s| s.guard.retains_session())
    }
    pub(crate) fn revision(&self) -> Option<u64> {
        self.snapshot.as_ref().map(|s| s.revision)
    }

    pub(crate) fn same_binding(&self, other: &Self) -> bool {
        match (&self.snapshot, &other.snapshot) {
            (Some(a), Some(b)) => {
                a.revision == b.revision
                    && a.owner == b.owner
                    && a.guard.retains_session() == b.guard.retains_session()
                    && a.mail_revision == b.mail_revision
                    && a.campus_preference == b.campus_preference
            }
            (None, None) => true,
            _ => false,
        }
    }

    pub(crate) async fn save_campus(
        &self,
        preference: ubaa_core::facade::CampusPreference,
    ) -> Result<()> {
        self.transaction(move |tx, state| {
            state.campus_preference = Some(preference);
            materials::save(tx, state)
        })
        .await
    }

    pub(crate) async fn reopen(&self) -> Result<Self> {
        let current = self.current.clone();
        Self::open(self.root.clone(), self.vault.clone(), move || current()).await
    }

    pub(crate) fn controlled(&self, control: crate::command::CommandControl) -> Self {
        let current = self.current.clone();
        Self {
            current: Arc::new(move || current() && control.check().is_ok()),
            ..self.clone()
        }
    }

    fn bound(&self) -> Result<&Snapshot> {
        self.snapshot.as_ref().ok_or(Error::Conflict)
    }

    fn replace_snapshot(&mut self, snapshot: Snapshot) {
        if let Some(previous) = self.snapshot.replace(snapshot) {
            previous.guard.revoke();
        }
    }

    pub(crate) async fn transaction<T: Send + 'static>(
        &self,
        action: impl FnOnce(&mut Transaction<'_>, &mut AccountState) -> crate::vault::Result<T>
        + Send
        + 'static,
    ) -> Result<T> {
        let session = self.clone();
        tokio::task::spawn_blocking(move || {
            session.vault.coordinate_while(
                || (session.current)(),
                |tx| {
                    let mut index = match (&session.snapshot, materials::load(tx, &session.root)?) {
                        (None, None) => AccountState::default(),
                        (Some(expected), Some(index)) if expected.matches(&index) => index,
                        _ => return Err(crate::vault::Error::InvalidInput),
                    };
                    if !(session.current)() {
                        return Err(crate::vault::Error::Cancelled);
                    }
                    action(tx, &mut index)
                },
            )
        })
        .await
        .map_err(|_| Error::Material)?
        .map_err(Error::from)
    }

    /// 只向本机认证流程提供与当前已登录账号和代次匹配的材料。
    pub(crate) async fn saved_login(&self) -> Result<Option<SecretValue>> {
        self.transaction(|tx, state| {
            let Some(owner) = state.active().filter(|_| state.can_restore) else {
                return Ok(None);
            };
            Ok(materials::restore(tx, &owner.username)?
                .map(|value| SecretValue::new(value.as_str())))
        })
        .await
    }

    /// 仅在 Core 明确判定凭据错误时调用。误填的新密码不影响另一条已保存凭据。
    pub(crate) async fn clear_rejected_password(
        &self,
        username: &str,
        password: &SecretValue,
    ) -> Result<()> {
        if self.username() != Some(username) {
            return Ok(());
        }
        let password = password.clone();
        self.transaction(move |tx, state| {
            if let Some(saved) = materials::credential(tx)?
                && state
                    .active()
                    .is_some_and(|owner| owner.username == saved.username)
                && saved.password.as_str() == password.expose_secret()
            {
                tx.delete(materials::CREDENTIAL)?;
            }
            Ok(())
        })
        .await
    }

    // 交互入口在 Core 内校验各路线身份，只接受这次继续操作直接返回的学号。
    pub(crate) async fn finish_interactive(
        &mut self,
        client: Arc<UbaaClient>,
        handle: &ubaa_core::facade::InteractiveLoginHandle,
        route: ubaa_core::facade::ConnectionMode,
        clear_previous: bool,
        remember_password: Option<bool>,
        password: SecretValue,
    ) -> Result<ubaa_core::facade::LoginOutcome> {
        let outcome = client
            .continue_interactive_login_for_host(handle, route, false)
            .await?;
        let username = outcome
            .profile
            .as_ref()
            .and_then(|p| p.school_id.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or(Error::Conflict)?
            .to_owned();
        let result = self
            .register_candidate(
                client.clone(),
                username,
                clear_previous,
                remember_password,
                password,
                handle.clone(),
            )
            .await;
        client
            .finish_interactive_login_diagnostics(handle, result.is_ok())
            .await;
        result?;
        Ok(outcome)
    }

    async fn register_candidate(
        &mut self,
        client: Arc<UbaaClient>,
        username: String,
        clear_previous: bool,
        remember_password: Option<bool>,
        password: SecretValue,
        login: InteractiveLoginHandle,
    ) -> Result<()> {
        if !clear_previous
            && self
                .username()
                .is_some_and(|owner| !owner.eq_ignore_ascii_case(&username))
        {
            return Err(Error::Client(UbaaError::invalid_input(
                "如要切换账号并清除原账号的本机数据，请在 CLI 登录时加 --clear-previous",
            )));
        }
        let mut candidate = self.clone();
        let snapshot = self
            .transaction(move |tx, index| {
                let current = || login.is_active() && (candidate.current)();
                if !current() {
                    return Err(crate::vault::Error::Cancelled);
                }
                if index
                    .active()
                    .is_some_and(|owner| !owner.username.eq_ignore_ascii_case(&username))
                {
                    materials::clear(tx, &candidate.root, index)?;
                }
                // 仅同号、未撤销且已经允许自动登录的旧记录可沿用。新账号默认不保存。
                let remember = match remember_password {
                    Some(choice) => choice,
                    None => {
                        index.can_restore
                            && materials::credential(tx)?
                                .is_some_and(|value| value.permits(&username))
                    }
                };
                materials::begin_activation(tx, index, &username)?;
                let snapshot = Snapshot::new(index);
                candidate.snapshot = Some(snapshot.clone());
                // 持有同一个跨进程锁完成本机激活。失败时磁盘仍是 Activating，重开只做清理。
                let activated = (|| -> Result<()> {
                    candidate.activate(&client, tx, index)?;
                    if !current() {
                        return Err(Error::Conflict);
                    }
                    materials::persist_login(tx, index, &password, remember)?;
                    if !current() {
                        return Err(Error::Conflict);
                    }
                    index.pending = None;
                    materials::save(tx, index)?;
                    Ok(())
                })();
                if let Err(error) = activated {
                    snapshot.guard.revoke();
                    // 立即清理，若存储本身不可用，下次打开仍会按中断登记处理。
                    materials::load(tx, &candidate.root)?;
                    return Ok(Err(error));
                }
                Ok(Ok(snapshot))
            })
            .await??;
        self.replace_snapshot(snapshot);
        Ok(())
    }
    /// # Errors
    /// 撤销后身份变化、缺钥或文件仍在使用时停止清除。
    pub async fn clear_local(&mut self) -> Result<()> {
        let root = self.root.clone();
        let snapshot = self
            .transaction(move |tx, state| {
                if state.can_restore {
                    return Err(crate::vault::Error::InvalidInput);
                }
                materials::clear(tx, &root, state)?;
                Ok(Snapshot::new(state))
            })
            .await?;
        self.replace_snapshot(snapshot);
        Ok(())
    }
    /// 先发布撤销代次，后续清理只使用该代次。
    /// # Errors
    /// 快照已变更或撤销无法持久化时禁止继续清理。
    pub async fn revoke(&mut self) -> Result<Logout> {
        let (revoked, owner) = self
            .transaction(|tx, index| {
                let owner = index.owner.clone();
                if let Some(owner) = &owner {
                    tx.delete(&format!("sync-rvk.{}", owner.data_id))?;
                    tx.delete(&format!("sync-ai-keys.{}", owner.data_id))?;
                    tx.delete(&format!("mail-credential.{}", owner.data_id))?;
                }
                tx.delete(materials::CREDENTIAL)?;
                index.revoke()?;
                index.campus_preference = None;

                materials::save(tx, index)?;
                Ok((Snapshot::new(index), owner))
            })
            .await?;
        self.replace_snapshot(revoked.clone());
        Ok(Logout {
            session: self.clone(),
            cleanup: Snapshot { owner, ..revoked },
        })
    }
}

/// 仅本次登出清理保留原账号别名，所有操作使用新发布的撤销代次。
pub struct Logout {
    session: Session,
    cleanup: Snapshot,
}

pub use cache::Binding;

pub use recovery::ClientLease;
