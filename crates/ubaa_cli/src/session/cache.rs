#[cfg(test)]
mod tests;
use super::{
    Error, Result, Session, Snapshot,
    materials::{self, Key},
};
use std::path::Path;
use ubaa_core::{
    account::{AccountId, AccountPaths},
    crypto::AccountKey,
    facade::{
        AgendaStore, CacheError, CacheLimits, CampusPreference, OfflineCache, UbaaClient, UserDb,
        ValueDomain,
    },
};

impl Snapshot {
    fn paths(&self, root: &Path) -> Result<AccountPaths> {
        let id = AccountId::parse(&self.account()?.data_id)?;
        Ok(AccountPaths::new(root, id))
    }

    pub(super) fn encrypted_sessions(
        &self,
        root: &Path,
        key: &Key,
    ) -> Result<ubaa_core::session::EncryptedFileSessionStore> {
        use ubaa_core::session::EncryptedFileSessionStore;
        Ok(EncryptedFileSessionStore::new(
            &self.paths(root)?,
            &AccountKey::from_bytes(**key),
        )?)
    }

    pub(super) fn open_user_db(&self, root: &Path, key: &Key) -> Result<UserDb> {
        Ok(UserDb::open_shared(
            root,
            &self.account()?.data_id,
            &AccountKey::from_bytes(**key),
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
            &AccountKey::from_bytes(**key),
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
    fn has_cache(&self, root: &Path) -> Result<bool> {
        self.paths(root)?
            .cache_db()
            .try_exists()
            .map_err(|_| Error::Cache(CacheError::Unavailable))
    }
    fn has_user_db(&self, root: &Path) -> Result<bool> {
        self.paths(root)?
            .user_db()
            .try_exists()
            .map_err(|_| Error::Cache(CacheError::Unavailable))
    }
}

fn apply_campus_from_user_db(user_db: &UserDb, client: &UbaaClient) -> Result<()> {
    let pref = user_db
        .read_value(ValueDomain::Preferences, "campus_preference")?
        .map(serde_json::from_value::<CampusPreference>)
        .transpose()
        .map_err(|_| CacheError::Corrupt)?
        .unwrap_or(CampusPreference::Auto);
    client.set_campus_preference(pref);
    Ok(())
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
    pub(crate) async fn user_db(&self) -> Result<UserDb> {
        if !self.can_restore() {
            return Err(Error::Client(
                ubaa_core::facade::UbaaError::authentication_required("请先登录"),
            ));
        }
        let key = self.key().await?;
        self.bound()?.open_user_db(&self.root, &key)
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
    // 登记时已持有 Vault 跨进程锁，只用本次事务的材料，不能再次获取同一把锁。
    pub(super) fn activate(
        &self,
        client: &UbaaClient,
        key: &Key,
        mail: Option<super::mail::Credential>,
    ) -> Result<()> {
        let snapshot = self.bound()?;
        self.bind(client)?;
        client.activate_account(snapshot.encrypted_sessions(&self.root, key)?)?;
        let cache = snapshot.attach(&self.root, client, key, true)?;
        let result = cache.user_db().map_err(Error::from).and_then(|db| {
            apply_campus_from_user_db(&db, client)?;
            super::mail::restore_mail(client, Some(&db), mail)
        });
        client.unbind_repository();
        cache.close()?;
        result
    }
    /// 本机日程读取学校缓存时不得隐式新建空库。
    /// # Errors
    /// 缓存或密钥缺失、账号已退出、归属不符时失败。
    pub async fn school_cache(&self, client: &UbaaClient) -> Result<OfflineCache> {
        if !self.bound()?.has_cache(&self.root)? {
            return Err(Error::MissingCache);
        }
        self.bind(client)?;
        let cache = self
            .bound()?
            .attach(&self.root, client, &self.key().await?, false)?;
        self.refresh_user_prefs(client, Some(&cache)).await?;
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
        let cache = self.bind_cache(client, mode).await?;
        if mode != Binding::Sync {
            self.refresh_user_prefs(client, cache.as_ref()).await?;
        }
        Ok(cache)
    }

    pub(crate) async fn refresh_user_prefs(
        &self,
        client: &UbaaClient,
        cache: Option<&OfflineCache>,
    ) -> Result<()> {
        let user_db = match cache {
            Some(cache) => Some(cache.user_db()?),
            None => match self.user_db().await {
                Ok(store) => Some(store),
                Err(Error::MissingKey) => None,
                Err(e) => return Err(e),
            },
        };
        if let Some(db) = &user_db {
            apply_campus_from_user_db(db, client)?;
        }
        let mail = self
            .transaction(|tx, state| super::mail::read_mail(tx, state))
            .await?;
        super::mail::restore_mail(client, user_db.as_ref(), mail)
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
    /// 退出时同时停用账号缓存、同步和日程。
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
        let root = self.session.root();
        let key = self.logout_key(owner.clone()).await?;
        if self.cleanup.has_cache(root)? {
            match self.cleanup.open_cache(root, &key) {
                Ok(cache) => {
                    cache.deactivate()?;
                    cache.close()?;
                }
                Err(error) => {
                    // 损坏的缓存不应让独立日程和同步句柄继续写入。
                    if self.cleanup.has_user_db(root)? {
                        self.cleanup.open_user_db(root, &key)?.deactivate()?;
                    }
                    return Err(error);
                }
            }
        } else if self.cleanup.has_user_db(root)? {
            self.cleanup.open_user_db(root, &key)?.deactivate()?;
        }
        Ok(())
    }
    async fn logout_key(&self, owner: super::Owner) -> Result<Key> {
        self.session
            .transaction(move |tx, index| {
                if index.active() != Some(&owner) {
                    return Err(crate::vault::Error::InvalidInput);
                }
                materials::logout_key(tx, &owner.data_id)
            })
            .await
    }
}
