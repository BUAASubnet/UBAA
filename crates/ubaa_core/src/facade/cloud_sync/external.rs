//! 正文保存在独立数据库的同步域。先提交业务数据，再推进游标，允许中断后重复合并。
use super::{CacheError, Job, Listing, Result, RootVaultKey, SyncDomain, SyncStore, UbaaClient};
use uuid::Uuid;

pub struct EncryptedStateSync<'a> {
    job: Job<'a>,
    _lock: tokio::sync::MutexGuard<'a, ()>,
    listing: Option<Listing>,
}

impl<'a> EncryptedStateSync<'a> {
    /// # Errors
    /// 账号、保险库或开关失效，或已有同步任务。
    pub fn begin(
        client: &'a UbaaClient,
        store: &'a SyncStore,
        domain: SyncDomain,
        rvk: &'a RootVaultKey,
        now: i64,
    ) -> Result<Self> {
        if !matches!(domain, SyncDomain::AiMemory | SyncDomain::AiHistory) {
            return Err(CacheError::InvalidInput.into());
        }
        let lock = store.sync_job.try_lock().map_err(|_| CacheError::Busy)?;
        let job = Job::new(client, store, domain, Some(rvk), now)?;
        job.check()?;
        Ok(Self {
            job,
            _lock: lock,
            listing: None,
        })
    }

    /// # Errors
    /// 账号、保险库或开关已变更。
    pub fn check(&self) -> Result<()> {
        self.job.check()
    }

    /// # Errors
    /// 回执未决、传输或合并失败时不推进目录版本。
    pub async fn pull(
        &mut self,
        force: bool,
        mut merge: impl FnMut(Uuid, &[u8]) -> Result<()>,
    ) -> Result<()> {
        let mut listing = self.job.listing(force).await?;
        let j = &self.job;
        if listing.changed
            && let Some(folder) = &listing.folder
        {
            for (cursor, bytes) in &listing.docs {
                merge(cursor.device_id, bytes)?;
            }
            j.check()?;
            j.store.confirm_listing(
                j.domain,
                folder.clone(),
                listing.strays,
                j.now,
                listing.own.is_some(),
                listing.docs.drain(..).map(|(cursor, _)| cursor),
            )?;
        }
        self.listing = Some(listing);
        Ok(())
    }

    /// # Errors
    /// 未拉取基版、明文超限、版本冲突或上传无法确认。
    pub async fn publish(&mut self, json: &[u8], force: bool) -> Result<()> {
        let listing = self.listing.take().ok_or(CacheError::InvalidInput)?;
        self.job
            .publish_with(&listing, force, true, |doc| {
                self.job.encode_payload(doc.publisher, json)
            })
            .await?;
        Ok(())
    }
}
