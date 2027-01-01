//! 每次推送先核对未决回执，再拉取，最多发起一次文件上传。
mod external;
pub use external::EncryptedStateSync;
mod presence;
mod schedules;
mod secrets;
mod transport;
mod vault;
use crate::sync::crypto::{self, CryptoError};
pub use crate::sync::remote::{CHUNK_PATH, INDEX_PATH, STATE_PATH};
pub use crate::sync::{
    FolderCursor, FolderLocation, ListedSyncObject, SecretsApplyToken, SyncStore,
    crypto::{KeyPurpose, RootVaultKey, decrypt_payload, encrypt_payload},
};
use crate::{
    cache::CacheError,
    error::UbaaError,
    facade::{
        UbaaClient,
        bhpan::{MAX_SYNC_MEMORY_BYTES, state::Binding},
    },
    sync::{KvSyncDocument, RemoteCursor, SyncDomain, SyncDomainSummary, SyncRemoteError, remote},
};
use SyncDomain::Preferences as PREF;
pub use presence::CloudSyncPresence;
pub use secrets::SecretsSyncOutcome;
use sha2::{Digest, Sha256};
use uuid::Uuid;
pub use vault::{RemoteVaultHead, VaultDiscovery};
use zeroize::Zeroizing;

#[derive(Debug, Eq, PartialEq)]
pub enum CloudSyncError {
    Local(CacheError),
    Remote(SyncRemoteError),
    Disabled,
    Crypto,
    VaultAlreadyExists,
    VaultNotFound,
    VaultForked(Vec<Uuid>),
    Conflict,
    OutcomeUnknown,
}
impl std::fmt::Display for CloudSyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Local(e) => e.fmt(f),
            Self::Remote(e) => e.fmt(f),
            Self::Crypto => f.write_str("同步密钥或加密文件无效"),
            Self::VaultAlreadyExists => f.write_str("云端已有保险库"),
            Self::VaultNotFound => f.write_str("未找到同步保险库"),
            Self::VaultForked(_) => f.write_str("请选择要解锁的保险库"),
            Self::Disabled => f.write_str("同步未开启"),
            Self::Conflict => f.write_str("云端同步版本冲突"),
            Self::OutcomeUnknown => f.write_str("同步发布结果待核对"),
        }
    }
}
impl std::error::Error for CloudSyncError {}
impl From<CacheError> for CloudSyncError {
    fn from(e: CacheError) -> Self {
        Self::Local(e)
    }
}
impl From<SyncRemoteError> for CloudSyncError {
    fn from(e: SyncRemoteError) -> Self {
        Self::Remote(e)
    }
}
impl From<UbaaError> for CloudSyncError {
    fn from(e: UbaaError) -> Self {
        Self::Remote(e.into())
    }
}
type Result<T> = std::result::Result<T, CloudSyncError>;

impl From<CryptoError> for CloudSyncError {
    fn from(_: CryptoError) -> Self {
        Self::Crypto
    }
}

struct Job<'a> {
    client: &'a UbaaClient,
    binding: Binding,
    store: &'a SyncStore,
    now: i64,
    domain: SyncDomain,
    vault: Option<(Uuid, Uuid, &'a RootVaultKey)>,
}
#[derive(Default)]
struct Listing {
    folder: Option<FolderCursor>,
    own: Option<(String, String)>,
    changed: bool,
    strays: u32,
    docs: Vec<(RemoteCursor, Zeroizing<Vec<u8>>)>,
}
impl UbaaClient {
    /// 直接使用目录条目中的大小与版本，跳过额外的元数据请求。
    /// # Errors
    /// 文件超限、版本失效或长度不符。
    pub async fn download_listed_sync_object(&self, item: &ListedSyncObject) -> Result<Vec<u8>> {
        let size = usize::try_from(item.size).map_err(|_| CacheError::Corrupt)?;
        if size >= MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity.into());
        }
        let bytes = remote::download_object(self, &item.docid, &item.rev, size).await?;
        if bytes.len() != size {
            return Err(CacheError::Corrupt.into());
        }
        Ok(bytes)
    }

    fn check_sync_store(&self, store: &SyncStore, binding: &Binding) -> Result<()> {
        if *binding != self.bhpan_binding()
            || !store.matches_sync_guard(self.account_fence().as_ref())
        {
            return Err(CacheError::Superseded.into());
        }
        // 保险库管理可以先于总开关，但退出后的同步库不能再发起云端写入。
        store.device_id()?;
        self.repository.with_sqlite_slot(|slot| {
            if slot.is_some_and(|repo| repo.account_alias() != store.account_alias()) {
                return Err(CacheError::Superseded);
            }
            Ok(())
        })?;
        self.check_school_requests()?;
        Ok(())
    }
    /// # Errors
    /// 账号变化、同步关闭或数据冲突。
    pub async fn pull_preferences(
        &self,
        store: &SyncStore,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        Job::new(self, store, PREF, None, now_ms)?
            .sync_kv(false, false)
            .await
    }
    /// # Errors
    /// 账号变化、同步关闭、版本冲突或上传无法确认。
    pub async fn push_preferences(
        &self,
        store: &SyncStore,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        Job::new(self, store, PREF, None, now_ms)?
            .sync_kv(true, force_republish)
            .await
    }
    /// # Errors
    /// 密钥失效、同步关闭、版本冲突或传输失败。
    pub async fn sync_private_preferences(
        &self,
        store: &SyncStore,
        rvk: &RootVaultKey,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        Job::new(
            self,
            store,
            SyncDomain::PrivatePreferences,
            Some(rvk),
            now_ms,
        )?
        .sync_kv(push, force_republish)
        .await
    }
    /// # Errors
    /// 密钥失效、同步关闭、缓存损坏或传输失败。
    pub async fn sync_imported_schedules(
        &self,
        store: &SyncStore,
        rvk: &RootVaultKey,
        push: bool,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        Job::new(
            self,
            store,
            SyncDomain::ImportedSchedules,
            Some(rvk),
            now_ms,
        )?
        .sync_kv(push, force_republish)
        .await
    }
}
impl<'a> Job<'a> {
    fn new(
        client: &'a UbaaClient,
        store: &'a SyncStore,
        domain: SyncDomain,
        rvk: Option<&'a RootVaultKey>,
        now: i64,
    ) -> Result<Self> {
        let binding = client.bhpan_binding();
        client.check_sync_store(store, &binding)?;
        let vault = if let Some(key) = rvk {
            let (v, k, _) = store
                .try_vault_identity()?
                .ok_or(CloudSyncError::VaultNotFound)?;
            if key.key_id(v)? != k {
                return Err(CryptoError.into());
            }
            Some((v, k, key))
        } else {
            None
        };
        Ok(Self {
            client,
            binding,
            store,
            now,
            domain,
            vault,
        })
    }
    fn check(&self) -> Result<()> {
        if self.binding != self.client.bhpan_binding()
            || !self
                .store
                .matches_sync_guard(self.client.account_fence().as_ref())
        {
            return Err(CacheError::Superseded.into());
        }
        if let Some((vault, key, _)) = self.vault
            && self.store.try_vault_identity()?.map(|(v, k, _)| (v, k)) != Some((vault, key))
        {
            return Err(CacheError::Superseded.into());
        }
        if !self.store.master_enabled()? || !self.store.domain_enabled(self.domain)? {
            return Err(CloudSyncError::Disabled);
        }
        Ok(())
    }
    fn limit(&self) -> usize {
        match self.domain {
            SyncDomain::ImportedSchedules => 8 * 1024 * 1024,
            SyncDomain::AiHistory => 4 * 1024 * 1024,
            _ => 2 * 1024 * 1024,
        }
    }
    fn path(&self) -> &'static [&'static str] {
        if self.domain == SyncDomain::AiHistory {
            INDEX_PATH
        } else {
            STATE_PATH
        }
    }
    fn purpose(&self) -> KeyPurpose {
        if self.domain == SyncDomain::SecretsVault {
            KeyPurpose::Secrets
        } else {
            KeyPurpose::Data
        }
    }
    fn filename(&self, device: Uuid) -> String {
        if self.domain == PREF {
            KvSyncDocument::filename(device)
        } else {
            format!("{}_{}.enc", self.domain.prefix(), device.simple())
        }
    }
    async fn sync_kv(&self, push: bool, force: bool) -> Result<SyncDomainSummary> {
        let _lock = self
            .store
            .sync_job
            .try_lock()
            .map_err(|_| CacheError::Busy)?;
        self.check()?;
        if self.domain == SyncDomain::ImportedSchedules {
            self.client.sync_imported_schedules_with_cache(self.store)?;
        }
        let listing = self.pull_kv(force).await?;
        if push
            && (self.store.domain_summary(self.domain)?.pending_count > 0
                || (force && !self.store.list_kv(self.domain)?.is_empty()))
        {
            self.publish(&listing, force, None).await?;
        }
        Ok(self.store.domain_summary(self.domain)?)
    }
    // 摘要不符时，显式覆盖仍需先合并远端版本，直接复用核对时下载的正文。
    async fn reconcile(
        &self,
        own: Option<&ListedSyncObject>,
        force: bool,
    ) -> Result<Option<Vec<u8>>> {
        let Some(p) = self.store.pending(self.domain)? else {
            return Ok(None);
        };
        let Some(item) = own else {
            if !force {
                return Err(CloudSyncError::OutcomeUnknown);
            }
            self.store.clear_pending(self.domain)?;
            return Ok(None);
        };
        let same = p.target.as_ref() == Some(&item.docid);
        if same && p.base_rev.as_ref() == Some(&item.rev) {
            self.store.clear_pending(self.domain)?;
            return Ok(None);
        }
        let mut verified = None;
        if !same || p.expected_rev.as_ref() != Some(&item.rev) {
            let bytes = self.client.download_listed_sync_object(item).await?;
            self.check()?;
            if Sha256::digest(&bytes)[..] != p.sha256 {
                if !force {
                    return Err(CloudSyncError::Conflict);
                }
                self.store.clear_pending(self.domain)?;
                return Ok(Some(bytes));
            }
            verified = Some(bytes);
        }
        self.store.confirm_kv_publish(
            self.domain,
            &item.docid,
            &item.rev,
            &p.sha256,
            &p.attempt.versions,
            self.now,
        )?;
        Ok(verified)
    }
    async fn list_state_objects(
        &self,
        folder: &FolderCursor,
    ) -> Result<(Vec<ListedSyncObject>, u32)> {
        let (mut objects, mut strays) = self
            .client
            .list_sync_objects(folder, self.domain.prefix())
            .await?;
        objects.retain(|o| {
            let valid = o.name == self.filename(o.device_id);
            if !valid {
                strays = strays.saturating_add(1);
            }
            valid
        });
        Ok((objects, strays))
    }
    async fn listing(&self, force: bool) -> Result<Listing> {
        let domain = self.domain;
        let pending = self.store.pending(domain)?.is_some();
        let cached = if pending {
            None
        } else {
            self.store.folder_cursor(domain)?
        };
        let location = self
            .client
            .locate_sync_folder(self.path(), cached.as_ref())
            .await?;
        self.check()?;
        let folder = match location {
            FolderLocation::Unchanged => {
                self.store.touch_domain(domain, self.now)?;
                return Ok(Listing {
                    folder: cached,
                    ..Listing::default()
                });
            }
            FolderLocation::Missing => {
                self.reconcile(None, force).await?;
                self.store.forget_folder(domain)?;
                return Ok(Listing::default());
            }
            FolderLocation::Found(f) => f,
        };
        let (objects, strays) = self.list_state_objects(&folder).await?;
        self.check()?;
        let device = self.store.device_id()?;
        let own = objects.iter().find(|o| o.device_id == device);
        let mut verified = self.reconcile(own, force).await?;
        let mut cursors = self.store.remote_cursors(domain)?;
        // 外部库单独确认本机修改。核对未决写入后，交还已发布的快照供其逐条比对。
        if pending && matches!(domain, SyncDomain::AiMemory | SyncDomain::AiHistory) {
            cursors.remove(&device);
        }
        let mut docs = Vec::new();
        for item in &objects {
            if cursors
                .get(&item.device_id)
                .is_some_and(|c| c.docid == item.docid && c.rev == item.rev)
            {
                continue;
            }
            let bytes = if item.device_id == device
                && let Some(bytes) = verified.take()
            {
                bytes
            } else {
                self.client.download_listed_sync_object(item).await?
            };
            self.check()?;
            let cursor = RemoteCursor {
                device_id: item.device_id,
                publication: 0,
                docid: item.docid.clone(),
                rev: item.rev.clone(),
                sha256: Some(Sha256::digest(&bytes).to_vec()),
            };
            let raw = if let Some((vault, key, rvk)) = self.vault {
                let header = crypto::header(&bytes)?;
                if header.vault_id != vault {
                    continue;
                }
                if header.key_id != key {
                    return Err(CryptoError.into());
                }
                decrypt_payload(
                    rvk,
                    self.purpose(),
                    vault,
                    domain.slug(),
                    item.device_id,
                    &item.name,
                    &bytes,
                    self.limit(),
                )?
            } else {
                bytes
            };
            docs.push((cursor, Zeroizing::new(raw)));
        }
        self.check()?;
        Ok(Listing {
            folder: Some(folder),
            own: own.map(|o| (o.docid.clone(), o.rev.clone())),
            changed: true,
            strays,
            docs,
        })
    }
    async fn pull_kv(&self, force: bool) -> Result<Listing> {
        let mut listing = self.listing(force).await?;
        if listing.changed
            && let Some(folder) = &listing.folder
        {
            let mut docs = Vec::new();
            for (cursor, bytes) in listing.docs.drain(..) {
                let doc = if self.domain == PREF {
                    KvSyncDocument::decode(&bytes, PREF, cursor.device_id)?
                } else {
                    serde_json::from_slice(&bytes).map_err(|_| CacheError::Corrupt)?
                };
                docs.push((cursor, doc));
            }
            self.store.merge_listing(
                self.domain,
                docs,
                folder.clone(),
                listing.strays,
                self.now,
                listing.own.is_some(),
            )?;
        }
        match self.domain {
            PREF => self.client.sync_judge_link_overrides(self.store)?,
            SyncDomain::ImportedSchedules => {
                self.client.sync_imported_schedules_with_cache(self.store)?;
            }
            _ => {}
        }
        Ok(listing)
    }
    fn encode(
        &self,
        doc: &KvSyncDocument,
        secrets: Option<&secrets::SecretDocument>,
    ) -> crate::cache::CacheResult<Vec<u8>> {
        if self.vault.is_none() {
            return doc.encode();
        }
        let json = Zeroizing::new(if let Some(s) = secrets {
            s.encode(doc)?
        } else {
            serde_json::to_vec(doc).map_err(|_| CacheError::Corrupt)?
        });
        self.encode_payload(doc.publisher, &json)
    }
    fn encode_payload(&self, publisher: Uuid, json: &[u8]) -> crate::cache::CacheResult<Vec<u8>> {
        let (vault, key, rvk) = self.vault.ok_or(CacheError::Corrupt)?;
        if json.len() > self.limit() {
            return Err(CacheError::Capacity);
        }
        let bytes = encrypt_payload(
            rvk,
            self.purpose(),
            vault,
            key,
            self.domain.slug(),
            publisher,
            &self.filename(publisher),
            json,
        )
        .map_err(|_| CacheError::Unavailable)?;
        if bytes.len() >= MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity);
        }
        Ok(bytes)
    }
    async fn publish(
        &self,
        listing: &Listing,
        force: bool,
        secrets: Option<&secrets::SecretDocument>,
    ) -> Result<Option<RemoteCursor>> {
        self.publish_with(listing, force, force || secrets.is_some(), |doc| {
            self.encode(doc, secrets)
        })
        .await
    }
    async fn publish_with(
        &self,
        listing: &Listing,
        force: bool,
        republish: bool,
        encode: impl FnOnce(&KvSyncDocument) -> crate::cache::CacheResult<Vec<u8>>,
    ) -> Result<Option<RemoteCursor>> {
        self.check()?;
        let folder = match &listing.folder {
            Some(f) => f.clone(),
            None => self.client.ensure_sync_folder(self.path()).await?,
        };
        self.check()?;
        let Some(p) = self.store.prepare_state(
            self.domain,
            self.now,
            republish,
            listing.changed.then_some(&listing.own),
            encode,
        )?
        else {
            return Ok(None);
        };
        let name = self.filename(p.document.publisher);
        let base = p.base.as_ref().map(|(id, rev)| (id.as_str(), rev.as_str()));
        let response = remote::upload_state_object_tracked(
            self.client,
            &folder.docid,
            &name,
            &p.bytes,
            base,
            force,
            |id, rev| {
                self.check()
                    .and_then(|()| {
                        Ok(self
                            .store
                            .expect_revision(self.domain, p.attempt, id, rev)?)
                    })
                    .map_err(|_| UbaaError::outcome_unknown("无法记录同步发布版本"))
            },
        )
        .await;
        self.check()?;
        match response {
            Ok((id, rev)) => {
                self.store.confirm_kv_publish(
                    self.domain,
                    &id,
                    &rev,
                    &p.sha256,
                    &p.versions,
                    self.now,
                )?;
                Ok(Some(RemoteCursor {
                    device_id: p.document.publisher,
                    publication: 0,
                    docid: id,
                    rev,
                    sha256: Some(p.sha256.to_vec()),
                }))
            }
            Err(SyncRemoteError::VersionConflict) => {
                self.store.clear_pending(self.domain)?;
                self.store.invalidate_directory_revision(self.domain)?;
                if matches!(
                    self.domain,
                    PREF | SyncDomain::PrivatePreferences | SyncDomain::ImportedSchedules
                ) {
                    self.pull_kv(false).await?;
                }
                Err(CloudSyncError::Conflict)
            }
            Err(_) => Err(CloudSyncError::OutcomeUnknown),
        }
    }
}
