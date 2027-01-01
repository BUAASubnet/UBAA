use super::{
    Binding, CacheError, CloudSyncError, FolderCursor, FolderLocation, ListedSyncObject, Result,
    STATE_PATH, SyncStore, UbaaClient, remote,
};
use crate::sync::crypto::{self, CryptoError, KeyEnvelope, RootVaultKey};
use std::collections::BTreeMap;
use uuid::Uuid;

#[derive(Debug, Clone, Eq, PartialEq)]
pub struct VaultDiscovery {
    pub vaults: Vec<RemoteVaultHead>,
}
#[derive(Debug, Clone, Eq, PartialEq)]
pub struct RemoteVaultHead {
    pub vault_id: Uuid,
    pub key_id: Uuid,
    pub version: u64,
    pub docid: String,
    pub rev: String,
    pub envelope: KeyEnvelope,
}
fn filename(vault: Uuid, version: u64) -> String {
    format!("key_{}_{version:020}.json", vault.simple())
}

impl UbaaClient {
    async fn vault_files(
        &self,
    ) -> Result<(Option<FolderCursor>, BTreeMap<Uuid, ListedSyncObject>)> {
        let mut latest = BTreeMap::<Uuid, ListedSyncObject>::new();
        let FolderLocation::Found(folder) =
            remote::locate_folder_fast(self, STATE_PATH, None).await?
        else {
            return Ok((None, latest));
        };
        let (files, _) = remote::list_domain_objects(self, &folder.docid, "key").await?;
        for item in files {
            if item.publication == 0 || item.name != filename(item.device_id, item.publication) {
                return Err(CryptoError.into());
            }
            if latest
                .get(&item.device_id)
                .is_none_or(|old| item.publication > old.publication)
            {
                latest.insert(item.device_id, item);
            }
        }
        Ok((Some(folder), latest))
    }
    /// 只下载各保险库的最高版本，损坏时禁止静默回退。
    /// # Errors
    /// 目录读取失败、账号变化或密钥文件无效。
    pub async fn discover_sync_vaults(&self) -> Result<VaultDiscovery> {
        self.check_school_requests()?;
        let binding = self.bhpan_binding();
        let (_, files) = self.vault_files().await?;
        let mut vaults = Vec::new();
        for (vault_id, file) in files {
            if binding != self.bhpan_binding() {
                return Err(CacheError::Superseded.into());
            }
            let bytes = self.download_listed_sync_object(&file).await?;
            let envelope: KeyEnvelope = serde_json::from_slice(&bytes).map_err(|_| CryptoError)?;
            envelope.validate()?;
            if envelope.vault_id != vault_id || envelope.version != file.publication {
                return Err(CryptoError.into());
            }
            vaults.push(RemoteVaultHead {
                vault_id,
                key_id: envelope.key_id,
                version: envelope.version,
                docid: file.docid,
                rev: file.rev,
                envelope,
            });
        }
        if binding != self.bhpan_binding() {
            return Err(CacheError::Superseded.into());
        }
        Ok(VaultDiscovery { vaults })
    }
    async fn publish_key(
        &self,
        store: &SyncStore,
        binding: &Binding,
        folder: &FolderCursor,
        e: &KeyEnvelope,
    ) -> Result<()> {
        self.check_sync_store(store, binding)?;
        let bytes = serde_json::to_vec(e).map_err(|_| CryptoError)?;
        remote::upload_immutable_object(
            self,
            &folder.docid,
            &filename(e.vault_id, e.version),
            &bytes,
        )
        .await?;
        self.check_sync_store(store, binding)?;
        store.bind_vault(e)?;
        Ok(())
    }
    async fn new_vault(
        &self,
        store: &SyncStore,
        passphrase: &str,
        reset: bool,
    ) -> Result<RootVaultKey> {
        let _lock = store.sync_job.try_lock().map_err(|_| CacheError::Busy)?;
        let binding = self.bhpan_binding();
        self.check_sync_store(store, &binding)?;
        let (folder, files) = self.vault_files().await?;
        if !reset && !files.is_empty() {
            return Err(CloudSyncError::VaultAlreadyExists);
        }
        self.check_sync_store(store, &binding)?;
        let passphrase = zeroize::Zeroizing::new(passphrase.to_owned());
        let (envelope, key) =
            tokio::task::spawn_blocking(move || crypto::create_vault(&passphrase))
                .await
                .map_err(|_| CacheError::Unavailable)??;
        self.check_sync_store(store, &binding)?;
        let folder = match folder {
            Some(f) => f,
            None => remote::ensure_folder_path(self, STATE_PATH).await?,
        };
        self.publish_key(store, &binding, &folder, &envelope)
            .await?;
        Ok(key)
    }
    /// # Errors
    /// 云端已有保险库、口令无效或新建失败。
    pub async fn init_sync_vault(
        &self,
        store: &SyncStore,
        passphrase: &str,
        _now_ms: i64,
    ) -> Result<RootVaultKey> {
        self.new_vault(store, passphrase, false).await
    }
    /// 保留旧密钥文件，其他设备可显式选择要解锁的保险库。
    /// # Errors
    /// 口令无效、账号变化或新建失败。
    pub async fn reset_sync_vault(
        &self,
        store: &SyncStore,
        new_passphrase: &str,
        _now_ms: i64,
    ) -> Result<RootVaultKey> {
        self.new_vault(store, new_passphrase, true).await
    }
    /// # Errors
    /// 未选择分叉、保险库缺失、口令错误或账号失效。
    pub async fn unlock_sync_vault(
        &self,
        store: &SyncStore,
        passphrase: &str,
        vault_id: Option<Uuid>,
    ) -> Result<RootVaultKey> {
        let _lock = store.sync_job.try_lock().map_err(|_| CacheError::Busy)?;
        let binding = self.bhpan_binding();
        self.check_sync_store(store, &binding)?;
        let heads = self.discover_sync_vaults().await?.vaults;
        if vault_id.is_none() && heads.len() > 1 {
            return Err(CloudSyncError::VaultForked(
                heads.iter().map(|v| v.vault_id).collect(),
            ));
        }
        let head = heads
            .into_iter()
            .find(|v| vault_id.is_none_or(|id| id == v.vault_id))
            .ok_or(CloudSyncError::VaultNotFound)?;
        let passphrase = zeroize::Zeroizing::new(passphrase.to_owned());
        let (envelope, key) = tokio::task::spawn_blocking(move || {
            let key = crypto::unlock_vault(&head.envelope, &passphrase)?;
            Ok::<_, CryptoError>((head.envelope, key))
        })
        .await
        .map_err(|_| CacheError::Unavailable)??;
        self.check_sync_store(store, &binding)?;
        store.bind_vault(&envelope)?;
        Ok(key)
    }
    /// # Errors
    /// 本机密钥过期、版本冲突、口令无效或发布失败。
    pub async fn change_sync_passphrase(
        &self,
        store: &SyncStore,
        rvk: &RootVaultKey,
        new_passphrase: &str,
    ) -> Result<u64> {
        let _lock = store.sync_job.try_lock().map_err(|_| CacheError::Busy)?;
        let binding = self.bhpan_binding();
        self.check_sync_store(store, &binding)?;
        let (vault, key, version) = store
            .try_vault_identity()?
            .ok_or(CloudSyncError::VaultNotFound)?;
        let (folder, mut files) = self.vault_files().await?;
        let file = files.remove(&vault).ok_or(CloudSyncError::VaultNotFound)?;
        self.check_sync_store(store, &binding)?;
        let bytes = self.download_listed_sync_object(&file).await?;
        let current: KeyEnvelope = serde_json::from_slice(&bytes).map_err(|_| CryptoError)?;
        if (current.vault_id, current.key_id, current.version) != (vault, key, file.publication)
            || current.version < version
            || current.version >= i64::MAX as u64
        {
            return Err(CloudSyncError::Conflict);
        }
        let passphrase = zeroize::Zeroizing::new(new_passphrase.to_owned());
        let key = RootVaultKey::from_bytes(*rvk.as_bytes());
        let next = tokio::task::spawn_blocking(move || {
            crypto::rewrap_vault_passphrase(&current, &key, &passphrase)
        })
        .await
        .map_err(|_| CacheError::Unavailable)??;
        self.publish_key(
            store,
            &binding,
            &folder.ok_or(CloudSyncError::VaultNotFound)?,
            &next,
        )
        .await?;
        Ok(next.version)
    }
}
