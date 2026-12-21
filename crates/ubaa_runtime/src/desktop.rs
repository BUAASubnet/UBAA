//! 桌面共享身份、缓存和会话生命周期。
mod accounts;
mod cache;
mod index;
mod materials;
mod mcp;
mod paths;
mod recovery;
#[cfg(test)]
mod tests;

use crate::vault::{Transaction, Vault};
use index::{AccountState, Owner};
use std::{
    path::{Path, PathBuf},
    sync::Arc,
};
use ubaa_core::facade::{CacheError, SharedAccountGuard, UbaaClient, UbaaError};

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
type Result<T> = std::result::Result<T, Error>;

#[derive(Clone)]
struct Snapshot {
    owner: Option<Owner>,
    revision: u64,
    guard: SharedAccountGuard,
}
impl Snapshot {
    fn new(dir: &Path, index: &AccountState) -> crate::vault::Result<Self> {
        let guard = SharedAccountGuard::capture(dir, index.revision, index.can_restore)
            .map_err(|_| crate::vault::Error::Uncertain)?;
        Ok(Self {
            owner: index.owner.clone(),
            revision: index.revision,
            guard,
        })
    }
    fn bind(tx: &mut Transaction<'_>, index: &AccountState) -> crate::vault::Result<Self> {
        Self::new(&tx.account_generation_directory(index.revision)?, index)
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
                materials::load(tx, &session.root)?
                    .as_ref()
                    .map(|index| Snapshot::bind(tx, index))
                    .transpose()
            })?;
            Ok(session)
        })
        .await
        .map_err(|_| Error::Material)?
    }
    #[must_use]
    pub fn guard(&self) -> Option<SharedAccountGuard> {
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
    fn bound(&self) -> Result<&Snapshot> {
        self.snapshot.as_ref().ok_or(Error::Conflict)
    }

    // 不在材料锁内调用守卫的 check，直接比较同一事务读取的权威代次和归属。
    async fn transaction<T: Send + 'static>(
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
        if !clear_previous
            && self
                .username()
                .is_some_and(|owner| !owner.eq_ignore_ascii_case(&username))
        {
            return Err(Error::Client(UbaaError::invalid_input(
                "切换账号会清除本机缓存、AI 对话、个人记忆、自建日程、偏好和保存的密码。确认后请使用 --clear-previous",
            )));
        }
        let issuer = client.clone();
        let root = self.root.clone();
        self.snapshot = Some(
            self.transaction(move |tx, index| {
                issuer
                    .consume_login_identity(&identity)
                    .map_err(|_| crate::vault::Error::InvalidInput)?;
                if index
                    .active()
                    .is_some_and(|owner| !owner.username.eq_ignore_ascii_case(&username))
                {
                    materials::clear(tx, &root, index)?;
                }
                materials::register(tx, index, &username)?;
                materials::save(tx, index)?;
                Snapshot::bind(tx, index)
            })
            .await?,
        );
        self.activate(&client).await
    }
    /// # Errors
    /// 撤销后身份变化、缺钥或文件仍在使用时停止清除。
    pub async fn clear_local(&mut self) -> Result<()> {
        let root = self.root.clone();
        self.snapshot = Some(
            self.transaction(move |tx, state| {
                if state.can_restore {
                    return Err(crate::vault::Error::InvalidInput);
                }
                materials::clear(tx, &root, state)?;
                Snapshot::bind(tx, state)
            })
            .await?,
        );
        Ok(())
    }
    /// 先发布撤销代次，后续清理只使用该代次。
    /// # Errors
    /// 快照已变更或撤销无法持久化时禁止继续清理。
    pub async fn revoke(&mut self) -> Result<Logout> {
        let (revoked, owner) = self
            .transaction(|tx, index| {
                let owner = index.owner.clone();
                index.revoke()?;

                materials::save(tx, index)?;
                Ok((Snapshot::bind(tx, index)?, owner))
            })
            .await?;
        self.snapshot = Some(revoked.clone());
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

pub use accounts::{AssistantSlot, DesktopAccounts, DesktopState, ReconcileError};
pub use cache::Binding;
pub use materials::Credential;
pub use mcp::{McpGrant, McpScope};
pub use recovery::ClientLease;
