use super::{
    AiSnapshotRemote, AiSync, Cloud, Digest, Document, Path, Pending, Record, RemoteFiles, Sha256,
    SyncError, SyncReport, UbaaClient, document::Rows,
};
use std::collections::BTreeSet;

// 同一设备的发布序号固定宽度，目录已核实文件名和唯一性。
fn latest(files: &RemoteFiles) -> BTreeSet<&str> {
    let mut publishers = BTreeSet::new();
    files
        .files
        .iter()
        .rev()
        .filter(|name| {
            name.rsplit_once('_')
                .is_some_and(|(id, _)| publishers.insert(id))
        })
        .map(String::as_str)
        .collect()
}
impl AiSync {
    /// 用户同意后只读验证云端密钥，不创建目录，不修改开关。
    /// # Errors
    /// 读取失败、身份变化、恢复目标为空或密钥不匹配。
    pub async fn verify(
        &mut self,
        client: &UbaaClient,
        scratch: &Path,
        recover: bool,
    ) -> Result<(), SyncError> {
        self.verified_recovery = false;
        let guard = self.guard.clone();
        let mut remote = AiSnapshotRemote::connect(client, &guard, &self.owner, scratch).await?;
        self.verify_setup(&mut remote, recover).await
    }
    pub(super) async fn verify_setup(
        &mut self,
        cloud: &mut impl Cloud,
        recover: bool,
    ) -> Result<(), SyncError> {
        self.verified_recovery = false;
        let _job = self.acquire()?;
        self.check_setup(recover)?;
        let files = cloud.list().await?;
        if recover && files.files.is_empty() {
            return Err(SyncError::InvalidKey);
        }
        // 恢复码必须能打开保留目录中的每一份快照，不能仅凭某个设备的最新版本换钥。
        for name in &files.files {
            self.download(cloud, name).await?;
        }
        self.check_setup(recover)?;
        self.verified_recovery = recover;
        Ok(())
    }
    async fn download(&self, cloud: &mut impl Cloud, name: &str) -> Result<Document, SyncError> {
        let bytes = cloud.fetch(name).await?;
        let plain = self
            .cipher
            .open(name.as_bytes(), &bytes)
            .map_err(|_| SyncError::InvalidKey)?;
        let doc: Document = serde_json::from_slice(&plain).map_err(|_| SyncError::InvalidData)?;
        doc.validate()?;
        Ok(doc)
    }
    /// 只核对用户当前看到的未决操作。即使标记已经消失，也不能转成同步或清除。
    /// # Errors
    /// 标记已变更、云盘不可用或结果仍然未知。
    pub async fn check_pending(
        &self,
        client: &UbaaClient,
        scratch: &Path,
        id: &str,
    ) -> Result<(), SyncError> {
        if self.pending_id()?.as_deref() != Some(id) {
            return Err(SyncError::ConcurrentChange);
        }
        let mut remote =
            AiSnapshotRemote::connect(client, &self.guard, &self.owner, scratch).await?;
        self.check_only(&mut remote, id).await
    }
    pub(super) async fn check_only(
        &self,
        cloud: &mut impl Cloud,
        id: &str,
    ) -> Result<(), SyncError> {
        let _job = self.acquire()?;
        if self.pending_id()?.as_deref() != Some(id) {
            return Err(SyncError::ConcurrentChange);
        }
        let op = self.pending()?.ok_or(SyncError::ConcurrentChange)?;
        let files = cloud.list().await.map_err(|_| SyncError::OutcomeUnknown)?;
        self.reconcile(cloud, &op, &files).await
    }
    async fn reconcile(
        &self,
        cloud: &mut impl Cloud,
        op: &Pending,
        files: &RemoteFiles,
    ) -> Result<(), SyncError> {
        let confirmed = match op {
            Pending::Directory(target) => files.missing.is_none_or(|next| next > *target),
            Pending::Upload { name, digest } => {
                files.files.contains(name)
                    && cloud
                        .fetch(name)
                        .await
                        .is_ok_and(|data| Sha256::digest(data).as_slice() == digest)
            }
            Pending::Recycle(name) => files.missing.is_none() && !files.files.contains(name),
        };
        if !confirmed {
            return Err(SyncError::OutcomeUnknown);
        }
        self.finish(op)
    }
    // 准备失败没有待核对记录。明确拒绝仅解除本次标记，超时和断连必须保留标记。
    fn submitted(&self, op: &Pending, result: Result<(), SyncError>) -> Result<(), SyncError> {
        if result == Err(SyncError::Remote) && self.pending()?.as_ref() == Some(op) {
            self.reject(op)?;
        } else if result == Err(SyncError::OutcomeUnknown) && self.pending()?.is_none() {
            return Err(SyncError::Remote);
        }
        result
    }
    async fn locate(
        &self,
        cloud: &mut impl Cloud,
        mut files: RemoteFiles,
    ) -> Result<RemoteFiles, SyncError> {
        if files.missing.is_some()
            && self.transaction(|tx| {
                Ok(
                    tx.query_row("SELECT established FROM ai_sync WHERE id=1", [], |r| {
                        r.get::<_, bool>(0)
                    })?,
                )
            })?
        {
            return Err(SyncError::Remote);
        }
        for _ in 0..2 {
            let Some(target) = files.missing else { break };
            let op = Pending::Directory(target);
            self.submitted(&op, cloud.create(&|| self.mark(&op).is_ok()).await)?;
            files = cloud.list().await.map_err(|_| SyncError::OutcomeUnknown)?;
            self.reconcile(cloud, &op, &files).await?;
        }
        if files.missing.is_some() {
            return Err(SyncError::Remote);
        }
        Ok(files)
    }
    async fn documents(
        &self,
        cloud: &mut impl Cloud,
        files: &RemoteFiles,
        clear: bool,
    ) -> Result<Vec<Document>, SyncError> {
        if clear {
            // 每次只解密一份，保留删除所需的记录标识，不累计历史正文。
            let mut rows = Rows::new();
            for name in &files.files {
                let doc = self.download(cloud, name).await?;
                for id in doc.rows.into_keys() {
                    rows.insert(id, Record::deleted());
                }
            }
            return Ok(vec![Document { format: 1, rows }]);
        }
        let mut docs = Vec::new();
        for name in latest(files) {
            docs.push(self.download(cloud, name).await?);
        }
        Ok(docs)
    }
    fn covered(&self, doc: &Document) -> Result<bool, SyncError> {
        self.transaction(|tx| {
            use rusqlite::OptionalExtension;
            let mut versions = tx.prepare("SELECT version FROM ai_sync_versions WHERE id=?1")?;
            for (id, row) in &doc.rows {
                let Some(data) = versions
                    .query_row([id], |r| r.get::<_, Vec<u8>>(0))
                    .optional()?
                else {
                    return Ok(false);
                };
                let current: super::document::Version =
                    serde_json::from_slice(&data).map_err(|_| SyncError::Local)?;
                if !current.covers(&row.version) {
                    return Ok(false);
                }
            }
            Ok(true)
        })
    }
    pub(super) async fn exchange(
        &self,
        cloud: &mut impl Cloud,
        clear: bool,
    ) -> Result<SyncReport, SyncError> {
        let _job = self.acquire()?;
        let pending = self.pending()?;
        let mut files = cloud.list().await.map_err(|error| {
            if pending.is_some() {
                SyncError::OutcomeUnknown
            } else {
                error
            }
        })?;
        if let Some(op) = pending {
            self.reconcile(cloud, &op, &files).await?;
            return Ok(SyncReport {
                reconciled: true,
                ..SyncReport::default()
            });
        }
        files = self.locate(cloud, files).await?;
        let remote = self.documents(cloud, &files, clear).await?;
        let initial = latest(&files)
            .into_iter()
            .map(str::to_owned)
            .collect::<BTreeSet<_>>();
        // 空目录不是独占许可。尽量在本机提交前发现并发首发，仍以发布后的核对为准。
        if files.files.is_empty() {
            let current = cloud.list().await?;
            if current.missing.is_some() || !current.files.is_empty() {
                return Err(SyncError::ConcurrentChange);
            }
        }
        let (mut report, publication) = self.combine(&remote, clear)?;
        if let Some((name, bytes)) = publication {
            let op = Pending::Upload {
                name: name.clone(),
                digest: Sha256::digest(&bytes).to_vec(),
            };
            self.submitted(
                &op,
                cloud
                    .publish(&name, &bytes, &|| self.mark(&op).is_ok())
                    .await,
            )?;
            let verified = cloud.list().await.map_err(|_| SyncError::OutcomeUnknown)?;
            self.reconcile(cloud, &op, &verified).await?;
            report.published = true;
            if verified.files.len() != files.files.len() + 1
                || !files.files.is_subset(&verified.files)
            {
                return Err(SyncError::ConcurrentChange);
            }
            if !clear {
                files.files.insert(name);
            }
        }
        let keep = latest(&files);
        for old in &files.files {
            if !clear {
                if keep.contains(old.as_str()) {
                    continue;
                }
                // 回收前逐份核实，保留没有合并依据的旧分支。新发布的正文由本地合并事务给出。
                if !initial.contains(old) && !self.covered(&self.download(cloud, old).await?)? {
                    continue;
                }
            }
            let op = Pending::Recycle(old.clone());
            self.submitted(&op, cloud.recycle(old, &|| self.mark(&op).is_ok()).await)?;
            self.finish(&op)?;
            report.recycled += 1;
        }
        Ok(report)
    }
}
