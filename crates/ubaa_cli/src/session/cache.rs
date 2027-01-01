#[cfg(test)]
mod tests;
use super::{
    Error, Result, Session, Snapshot,
    materials::{self, Key},
};
use std::path::Path;
use ubaa_core::facade::{
    AgendaStore, CacheError, CacheKey, CacheLimits, OfflineCache, SyncStore, UbaaClient,
};

impl Snapshot {
    pub(super) fn encrypted_sessions(
        &self,
        root: &Path,
        key: &Key,
    ) -> Result<ubaa_core::session::EncryptedFileSessionStore> {
        use ubaa_core::{
            account::{AccountId, AccountPaths},
            crypto::AccountKey,
            session::EncryptedFileSessionStore,
        };
        let id = AccountId::parse(&self.account()?.data_id)?;
        Ok(EncryptedFileSessionStore::new(
            &AccountPaths::new(root, id),
            &AccountKey::from_bytes(**key),
        )?)
    }

    fn open_sync(&self, root: &Path) -> Result<SyncStore> {
        Ok(SyncStore::open_shared(
            root,
            &self.account()?.data_id,
            self.guard.clone(),
        )?)
    }
    pub(super) fn open_agenda(&self, root: &Path) -> Result<AgendaStore> {
        Ok(AgendaStore::open_shared(
            root,
            &self.account()?.data_id,
            self.guard.clone(),
        )?)
    }
    pub(super) fn open_cache(&self, root: &Path, key: &Key) -> Result<OfflineCache> {
        let account = self.account()?;
        Ok(OfflineCache::open_shared(
            root,
            &account.data_id,
            &account.username,
            CacheKey::new(**key),
            CacheLimits::default(),
            self.guard.clone(),
        )?)
    }
    fn attach(
        &self,
        root: &Path,
        client: &UbaaClient,
        key: &Key,
        activate: bool,
    ) -> Result<OfflineCache> {
        let username = &self.account()?.username;
        let cache = self.open_cache(root, key)?;
        if activate {
            cache.activate()?;
        }
        client.bind_offline_cache(&cache)?;
        client.remember_account_username(username);
        let verified = client
            .load_bootstrap_snapshot(Some(root), None)
            .map_err(Error::from)
            .and_then(|snapshot| {
                if let Some(profile) = snapshot
                    .display_profile
                    .map(ubaa_core::facade::CachedDisplayProfile::into_profile)
                {
                    let mut identities =
                        [profile.username.as_deref(), profile.school_id.as_deref()]
                            .into_iter()
                            .flatten()
                            .map(str::trim)
                            .filter(|v| !v.is_empty())
                            .peekable();
                    if identities.peek().is_some() && !identities.any(|v| v == username.trim()) {
                        return Err(Error::Conflict);
                    }
                }
                Ok(())
            });
        if let Err(error) = verified {
            client.unbind_repository();
            let _ = cache.close();
            return Err(error);
        }
        Ok(cache)
    }
    fn existing(&self, root: &Path, folder: &str) -> Result<bool> {
        let owner = self.account()?;
        root.join(folder)
            .join(format!("{}.sqlite", owner.data_id))
            .try_exists()
            .map_err(|_| Error::Cache(CacheError::Unavailable))
    }
}
impl Session {
    /// 按固定账号别名打开本机日程，不建立学校客户端。
    /// # Errors
    /// 账号未登记、守卫失效或日程库不可用时失败。
    pub fn agenda(&self) -> Result<AgendaStore> {
        if !self.can_restore() {
            return Err(Error::Conflict);
        }
        self.bound()?.open_agenda(&self.root)
    }
    pub(crate) fn sync_store(&self) -> Result<SyncStore> {
        if !self.can_restore() {
            return Err(Error::Client(
                ubaa_core::facade::UbaaError::authentication_required("请先登录"),
            ));
        }
        self.bound()?.open_sync(&self.root)
    }
    async fn key(&self) -> Result<Key> {
        self.transaction(materials::cache_key).await.map_err(|e| {
            if matches!(e, Error::Material) {
                Error::MissingKey
            } else {
                e
            }
        })
    }
    fn bind(&self, client: &UbaaClient) -> Result<()> {
        let snapshot = self.bound()?;
        client.activate_account_fence(&snapshot.guard, self.username().map(str::to_owned))?;
        if let Some(pref) = snapshot.campus_preference {
            client.set_campus_preference(pref);
        }
        Ok(())
    }
    pub(crate) async fn online_options(&self) -> Result<ubaa_core::facade::ClientOptions> {
        let key = self.key().await?;
        Ok(ubaa_core::facade::ClientOptions {
            sessions: std::sync::Arc::new(
                self.bound()?
                    .encrypted_sessions(&self.root, &key)?
                    .with_process_lock(self.vault.lock_path()),
            ),
            ..Default::default()
        })
    }
    pub(super) async fn activate(&self, client: &UbaaClient, key: &Key) -> Result<()> {
        let snapshot = self.bound()?;
        if snapshot.existing(&self.root, "agenda")? {
            self.agenda()?.activate()?;
        }
        if snapshot.existing(&self.root, "sync")? {
            self.sync_store()?.activate()?;
        }
        if let Some(pref) = snapshot.campus_preference {
            client.set_campus_preference(pref);
        }
        snapshot.attach(&self.root, client, key, true)?;
        self.restore_mail(client).await
    }
    /// 本机日程读取学校缓存时不得隐式新建空库。
    /// # Errors
    /// 缓存或密钥缺失、账号已退出、归属不符时失败。
    pub async fn school_cache(&self, client: &UbaaClient) -> Result<OfflineCache> {
        if !self.bound()?.existing(&self.root, "business-cache")? {
            return Err(Error::MissingCache);
        }
        self.bind(client)?;
        let cache = self
            .bound()?
            .attach(&self.root, client, &self.key().await?, false)?;
        self.restore_mail(client).await?;
        Ok(cache)
    }
    /// 同步仅使用账号会话；普通命令还可附加账号业务缓存。
    /// # Errors
    /// 写入必须有可用缓存，所有命令均拒绝身份不符或已失效的库。
    pub async fn bind_online(
        &self,
        client: &UbaaClient,
        mode: Binding,
    ) -> Result<Option<OfflineCache>> {
        self.bind(client)?;
        if mode != Binding::Sync {
            self.restore_mail(client).await?;
        }
        self.bind_cache(client, mode).await
    }

    pub(crate) async fn bind_cache(
        &self,
        client: &UbaaClient,
        mode: Binding,
    ) -> Result<Option<OfflineCache>> {
        if mode == Binding::Sync {
            return Ok(None);
        }
        let key = match self.key().await {
            Ok(key) => key,
            Err(Error::MissingKey) if mode != Binding::Write => {
                return Ok(None);
            }
            Err(e) => return Err(e),
        };

        match self.bound()?.attach(&self.root, client, &key, false) {
            Ok(cache) => Ok(Some(cache)),
            Err(Error::Cache(e))
                if mode == Binding::Read
                    && !matches!(e, CacheError::Inactive | CacheError::Superseded) =>
            {
                Ok(None)
            }
            Err(e) => Err(e),
        }
    }
}
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Binding {
    Read,
    Write,
    Sync,
}

impl super::Logout {
    /// 日程与已绑定库分别清理，一项失败不影响另一项。
    /// # Errors
    /// 返回日程或缓存清理失败，调用者仍应在撤销代次下执行 Core 注销。
    pub async fn prepare(&self, client: &UbaaClient) -> Result<()> {
        client.bind_account_fence_with_diagnostics(
            Some(self.cleanup.guard.clone()),
            self.cleanup.owner.as_ref().map(|a| a.username.clone()),
        );
        self.cleanup.guard.check()?;
        let Some(owner) = &self.cleanup.owner else {
            return Ok(());
        };
        let agenda = self.deactivate_agenda();
        let sync = self.deactivate_sync();
        let cache = self.deactivate_cache(client, owner.clone()).await;
        agenda.and(sync).and(cache)
    }
    fn deactivate_sync(&self) -> Result<()> {
        let root = self.session.root();
        if self.cleanup.existing(root, "sync")? {
            self.cleanup.open_sync(root)?.deactivate()?;
        }
        Ok(())
    }
    fn deactivate_agenda(&self) -> Result<()> {
        let root = self.session.root();
        if self.cleanup.existing(root, "agenda")? {
            self.cleanup.open_agenda(root)?.deactivate()?;
        }
        Ok(())
    }
    async fn deactivate_cache(&self, client: &UbaaClient, owner: super::Owner) -> Result<()> {
        let root = self.session.root();
        if !self.cleanup.existing(root, "business-cache")? {
            return Ok(());
        }
        let key = self
            .session
            .transaction(move |tx, index| {
                if index.active() != Some(&owner) {
                    return Err(crate::vault::Error::InvalidInput);
                }
                materials::logout_key(tx, &owner.data_id)
            })
            .await?;
        let cache = match self.cleanup.attach(root, client, &key, false) {
            Ok(cache) => cache,
            Err(Error::Cache(CacheError::Inactive)) => return Ok(()),
            Err(e) => return Err(e),
        };
        match cache.deactivate() {
            Ok(()) | Err(CacheError::Superseded) => Ok(()),
            Err(e) => Err(e.into()),
        }
    }
}
