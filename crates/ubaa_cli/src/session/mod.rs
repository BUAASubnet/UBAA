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
use ubaa_core::facade::{AccountFence, CacheError, UbaaClient, UbaaError};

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
        let key = |s: &Snapshot| (s.revision, s.mail_revision, s.campus_preference);
        self.snapshot.as_ref().map(key) == other.snapshot.as_ref().map(key)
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

    /// 只接受当前客户端显式登录签发的一次性身份。
    /// # Errors
    /// 身份过期、登录期间切号、材料写入或本机激活失败时返回错误。
    pub async fn register(&mut self, client: Arc<UbaaClient>, clear_previous: bool) -> Result<()> {
        let identity = client.take_verified_login_identity()?;
        let username = client.validate_login_identity(&identity)?;
        let issuer = client.clone();
        self.register_candidate(&client, username, clear_previous, move || {
            issuer.consume_login_identity(&identity)
        })
        .await
    }

    // 交互入口在 Core 内校验各路线身份，只接受这次继续操作直接返回的学号。
    pub(crate) async fn finish_interactive(
        &mut self,
        client: &Arc<UbaaClient>,
        handle: &ubaa_core::facade::InteractiveLoginHandle,
        route: ubaa_core::facade::ConnectionMode,
        pin: bool,
        clear_previous: bool,
    ) -> Result<ubaa_core::facade::LoginOutcome> {
        let outcome = client
            .continue_interactive_login_for_host(handle, route, pin)
            .await?;
        let username = outcome
            .profile
            .as_ref()
            .and_then(|p| p.school_id.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .ok_or(Error::Conflict)?
            .to_owned();
        let login = handle.clone();
        let result = self
            .register_candidate(client, username, clear_previous, move || {
                if login.is_active() {
                    Ok(())
                } else {
                    Err(UbaaError::invalid_input("交互登录已取消"))
                }
            })
            .await;
        client
            .finish_interactive_login_diagnostics(handle, result.is_ok())
            .await;
        result?;
        Ok(outcome)
    }

    async fn register_candidate(
        &mut self,
        client: &Arc<UbaaClient>,
        username: String,
        clear_previous: bool,
        consume: impl FnOnce() -> ubaa_core::facade::Result<()> + Send + 'static,
    ) -> Result<()> {
        if !clear_previous
            && self
                .username()
                .is_some_and(|owner| !owner.eq_ignore_ascii_case(&username))
        {
            return Err(Error::Client(UbaaError::invalid_input(
                "当前设置保留原账号的本机数据，无法切换账号",
            )));
        }
        let root = self.root.clone();
        let candidate = Arc::clone(client);
        let (snapshot, key) = self
            .transaction(move |tx, index| {
                consume().map_err(|_| crate::vault::Error::InvalidInput)?;
                if index
                    .active()
                    .is_some_and(|owner| !owner.username.eq_ignore_ascii_case(&username))
                {
                    materials::clear(tx, &root, index)?;
                }
                let key = materials::register(tx, index, &username)?;
                let snapshot = Snapshot::new(index);
                let store = snapshot
                    .encrypted_sessions(&root, &key)
                    .map_err(|_| crate::vault::Error::Unavailable)?;
                materials::save(tx, index)?;
                candidate
                    .activate_account_fence(&snapshot.guard, Some(username))
                    .and_then(|()| candidate.activate_account(store))
                    .map_err(|_| crate::vault::Error::Unavailable)?;
                Ok((snapshot, key))
            })
            .await?;
        self.replace_snapshot(snapshot);
        self.activate(client, &key).await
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
        let root = self.root.clone();
        let (revoked, owner, routes) = self
            .transaction(move |tx, index| {
                let owner = index.owner.clone();
                // 远端注销只需要两条路线的 Cookie。缺钥或密文损坏仍执行本机撤销。
                let routes = if index.can_restore {
                    owner
                        .as_ref()
                        .and_then(|owner| materials::logout_routes(tx, &root, &owner.data_id))
                } else {
                    None
                };
                if let Some(owner) = &owner {
                    materials::delete_session(&root, &owner.data_id)?;
                    tx.delete(&format!("sync-rvk.{}", owner.data_id))?;
                    tx.delete(&format!("sync-ai-keys.{}", owner.data_id))?;
                    tx.delete(&format!("mail-credential.{}", owner.data_id))?;
                }
                index.revoke()?;
                index.campus_preference = None;

                materials::save(tx, index)?;
                Ok((Snapshot::new(index), owner, routes))
            })
            .await?;
        self.replace_snapshot(revoked.clone());
        Ok(Logout {
            session: self.clone(),
            cleanup: Snapshot { owner, ..revoked },
            routes,
        })
    }
}

/// 仅本次登出清理保留原账号别名，所有操作使用新发布的撤销代次。
pub struct Logout {
    session: Session,
    cleanup: Snapshot,
    pub(crate) routes: Option<ubaa_core::session::MemorySessionStore>,
}

pub use cache::Binding;

pub use recovery::ClientLease;
