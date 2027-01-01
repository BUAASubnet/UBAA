//! 每次推送先核对未决回执，再拉取，最多发起一次文件上传。
mod presence;
use crate::{
    cache::CacheError,
    error::UbaaError,
    facade::{
        UbaaClient,
        bhpan::{MAX_SYNC_MEMORY_BYTES, state::Binding},
    },
    sync::{
        FolderCursor, FolderLocation, KvSyncDocument, ListedSyncObject, RemoteCursor, SyncDomain,
        SyncDomainSummary, SyncRemoteError, SyncStore,
        remote::{self, STATE_PATH},
    },
};
use SyncDomain::Preferences as PREF;
pub use presence::CloudSyncPresence;
use sha2::{Digest, Sha256};

#[derive(Debug, Eq, PartialEq)]
pub enum CloudSyncError {
    Local(CacheError),
    Remote(SyncRemoteError),
    Disabled,
    Conflict,
    OutcomeUnknown,
}
impl std::fmt::Display for CloudSyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Local(e) => e.fmt(f),
            Self::Remote(e) => e.fmt(f),
            Self::Disabled => f.write_str("偏好同步未开启"),
            Self::Conflict => f.write_str("云端偏好版本冲突"),
            Self::OutcomeUnknown => f.write_str("偏好发布结果待核对"),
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

struct Job<'a> {
    client: &'a UbaaClient,
    binding: Binding,
    store: &'a SyncStore,
    now: i64,
}
impl UbaaClient {
    /// 只读取云端，已有未决发布也只做核对。
    /// # Errors
    /// 账号变化、同步关闭、读取不完整或数据冲突。
    pub async fn pull_preferences(
        &self,
        store: &SyncStore,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        self.sync_preferences(store, now_ms, false, false).await
    }
    /// 显式强制重新发布时允许使用同名覆盖。
    /// # Errors
    /// 账号变化、同步关闭、数据冲突或上传无法确认。
    pub async fn push_preferences(
        &self,
        store: &SyncStore,
        force_republish: bool,
        now_ms: i64,
    ) -> Result<SyncDomainSummary> {
        self.sync_preferences(store, now_ms, true, force_republish)
            .await
    }
    async fn sync_preferences(
        &self,
        store: &SyncStore,
        now: i64,
        push: bool,
        force: bool,
    ) -> Result<SyncDomainSummary> {
        let _job = store
            .preference_job
            .try_lock()
            .map_err(|_| CacheError::Busy)?;
        let job = Job {
            client: self,
            store,
            now,
            binding: self.bhpan_binding(),
        };
        job.check()?;
        self.repository.with_sqlite_slot(|slot| {
            if slot.is_some_and(|repo| repo.account_alias() != store.account_alias()) {
                return Err(CacheError::Superseded);
            }
            Ok(())
        })?;
        self.check_school_requests()?;
        let folder = job.pull(force).await?;
        job.check()?;
        self.sync_judge_link_overrides(store)?;
        if push && store.domain_summary(PREF)?.pending_count > 0 {
            job.publish(folder, force).await?;
        }
        Ok(store.domain_summary(PREF)?)
    }
}

impl Job<'_> {
    fn check(&self) -> Result<()> {
        if self.binding != self.client.bhpan_binding()
            || !self
                .store
                .matches_sync_guard(self.client.account_fence().as_ref())
        {
            return Err(CacheError::Superseded.into());
        }
        if !self.store.master_enabled()? || !self.store.domain_enabled(PREF)? {
            return Err(CloudSyncError::Disabled);
        }
        Ok(())
    }
    async fn download(&self, item: &ListedSyncObject) -> Result<Vec<u8>> {
        let size = usize::try_from(item.size).map_err(|_| CacheError::Corrupt)?;
        if size >= MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity.into());
        }
        let bytes = remote::download_object(self.client, &item.docid, &item.rev, size).await?;
        if bytes.len() != size {
            return Err(CacheError::Corrupt.into());
        }
        Ok(bytes)
    }
    // 摘要不符时，显式覆盖仍需先合并远端版本，直接复用核对时下载的正文。
    async fn reconcile(
        &self,
        own: Option<&ListedSyncObject>,
        force: bool,
    ) -> Result<Option<Vec<u8>>> {
        let Some(p) = self.store.pending(PREF)? else {
            return Ok(None);
        };
        let Some(item) = own else {
            if !force {
                return Err(CloudSyncError::OutcomeUnknown);
            }
            self.store.clear_pending(PREF)?;
            return Ok(None);
        };
        let same = p.target.as_ref() == Some(&item.docid);
        if same && p.base_rev.as_ref() == Some(&item.rev) {
            self.store.clear_pending(PREF)?;
            return Ok(None);
        }
        if !same || p.expected_rev.as_ref() != Some(&item.rev) {
            let bytes = self.download(item).await?;
            self.check()?;
            if Sha256::digest(&bytes)[..] != p.sha256 {
                if !force {
                    return Err(CloudSyncError::Conflict);
                }
                self.store.clear_pending(PREF)?;
                return Ok(Some(bytes));
            }
        }
        self.store.confirm_kv_publish(
            PREF,
            &item.docid,
            &item.rev,
            &p.sha256,
            &p.attempt.versions,
            self.now,
        )?;
        Ok(None)
    }
    async fn pull(&self, force: bool) -> Result<Option<FolderCursor>> {
        let cached = if self.store.pending(PREF)?.is_none() {
            self.store.folder_cursor(PREF)?
        } else {
            None
        };
        let location = remote::locate_folder_fast(self.client, STATE_PATH, cached.as_ref()).await?;
        self.check()?;
        let folder = match location {
            FolderLocation::Unchanged => {
                self.store.touch_preferences(self.now)?;
                return Ok(cached);
            }
            FolderLocation::Missing => {
                self.reconcile(None, force).await?;
                self.store.forget_folder()?;
                return Ok(None);
            }
            FolderLocation::Found(f) => f,
        };
        let (objects, strays) =
            remote::list_domain_objects(self.client, &folder.docid, PREF.prefix()).await?;
        self.check()?;
        let device = self.store.device_id()?;
        let own = objects.iter().find(|o| o.device_id == device);
        let mut verified_bytes = self.reconcile(own, force).await?;
        let cursors = self.store.remote_cursors(PREF)?;
        let mut docs = Vec::new();
        for item in &objects {
            if cursors
                .get(&item.device_id)
                .is_some_and(|c| c.docid == item.docid && c.rev == item.rev)
            {
                continue;
            }
            let bytes = if own.is_some_and(|o| o.docid == item.docid)
                && let Some(bytes) = verified_bytes.take()
            {
                bytes
            } else {
                self.download(item).await?
            };
            let document = KvSyncDocument::decode(&bytes, PREF, item.device_id)?;
            docs.push((
                RemoteCursor {
                    device_id: item.device_id,
                    publication: item.publication,
                    docid: item.docid.clone(),
                    rev: item.rev.clone(),
                    sha256: Some(Sha256::digest(bytes).to_vec()),
                },
                document,
            ));
        }
        self.check()?;
        self.store.merge_preferences_listing(
            docs,
            folder.clone(),
            strays,
            self.now,
            own.is_some(),
        )?;
        Ok(Some(folder))
    }
    async fn publish(&self, folder: Option<FolderCursor>, force: bool) -> Result<()> {
        self.check()?;
        let folder = match folder {
            Some(f) => f,
            None => remote::ensure_folder_path(self.client, STATE_PATH).await?,
        };
        self.check()?;
        let Some(p) = self.store.prepare_kv_publish(PREF, self.now)? else {
            return Ok(());
        };
        let name = KvSyncDocument::filename(p.document.publisher);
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
                    .and_then(|()| Ok(self.store.expect_revision(PREF, p.attempt, id, rev)?))
                    .map_err(|_| UbaaError::outcome_unknown("无法记录偏好发布版本"))
            },
        )
        .await;
        self.check()?;
        match response {
            Ok((id, rev)) => {
                self.store
                    .confirm_kv_publish(PREF, &id, &rev, &p.sha256, &p.versions, self.now)?;
            }
            Err(SyncRemoteError::VersionConflict) => {
                self.store.clear_pending(PREF)?;
                self.store.invalidate_directory_revision()?;
                self.pull(false).await?;
                self.client.sync_judge_link_overrides(self.store)?;
                return Err(CloudSyncError::Conflict);
            }
            Err(_) => return Err(CloudSyncError::OutcomeUnknown),
        }
        Ok(())
    }
}
