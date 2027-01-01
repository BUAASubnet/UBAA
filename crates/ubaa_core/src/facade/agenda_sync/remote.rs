use super::{
    Binding,
    scratch::{self, Scratch},
};
use crate::sync::{FolderCursor, RemoteCursor};
use crate::{
    agenda::sync::{
        coordinator::{BeforeCommit, RemoteCommit, RemoteError, RemoteLocation, SyncRemote},
        publication::Publication,
    },
    domain::bhpan::{
        BhpanDupPolicy, BhpanFileVersion, BhpanItem, BhpanItemKind, BhpanPathLookup,
        BhpanVersionUploadOutcome, BhpanWriteIntent,
    },
    error::{ErrorCode, ErrorKind, UbaaError},
    facade::{
        UbaaClient,
        bhpan::{BhpanTransfer, MAX_SYNC_MEMORY_BYTES},
    },
};
use async_trait::async_trait;
use std::{
    collections::{BTreeMap, BTreeSet},
    path::{Path, PathBuf},
    time::Duration,
};

const DOWNLOAD_TIMEOUT: Duration = Duration::from_secs(30);
const UPLOAD_TIMEOUT: Duration = Duration::from_secs(45);
const RETAIN_OWN_SNAPSHOTS: usize = 3;
const MAX_CLEANUP_PER_RUN: usize = 10;

fn core_error(error: UbaaError) -> RemoteError {
    if error.is_bhpan_route_unverified() {
        RemoteError::Unverified
    } else {
        RemoteError::Core(error)
    }
}

const COMPONENTS: [&str; 2] = ["UBAA", "agenda_snapshots"];
pub(super) struct BhpanRemote<'a> {
    client: &'a UbaaClient,
    binding: Binding,
    stray_count: u32,
    scratch_root: &'a Path,
    creation: Option<(String, Vec<String>)>,
    folder: Option<String>,
    cursor: Option<FolderCursor>,
    last_listed_files: Vec<(Publication, String)>,
}
impl<'a> BhpanRemote<'a> {
    pub(super) fn new(client: &'a UbaaClient, binding: Binding, scratch_root: &'a Path) -> Self {
        Self {
            client,
            binding,
            stray_count: 0,
            scratch_root,
            creation: None,
            folder: None,
            cursor: None,
            last_listed_files: Vec::new(),
        }
    }
    fn resolve_listed_files(
        &mut self,
        files: Vec<BhpanItem>,
    ) -> Result<RemoteLocation<Vec<BhpanFileVersion>>, RemoteError> {
        let mut publications = BTreeMap::new();
        self.stray_count = 0;
        for file in files {
            let (BhpanItemKind::File, Ok(identity)) =
                (file.kind, Publication::parse_file_name(&file.name))
            else {
                self.stray_count = self.stray_count.saturating_add(1);
                continue;
            };
            if publications.insert(identity, file).is_some() {
                return Err(RemoteError::Failed);
            }
        }
        self.last_listed_files = publications
            .iter()
            .map(|(identity, file)| (*identity, file.handle.clone()))
            .collect();
        let mut publishers = BTreeSet::new();
        let mut versions = Vec::new();
        for (identity, file) in publications.into_iter().rev() {
            if publishers.insert(identity.publisher) {
                versions.push(
                    self.client
                        .bhpan_listed_version(&file)
                        .map_err(core_error)?,
                );
            }
        }
        Ok(RemoteLocation::Found(versions))
    }

    async fn list(
        &mut self,
        folder: String,
        cursor: FolderCursor,
    ) -> Result<RemoteLocation<Vec<BhpanFileVersion>>, RemoteError> {
        let files = self
            .client
            .bhpan_list_complete(&folder)
            .await
            .map_err(core_error)?;
        self.check_current()?;
        self.folder = Some(folder);
        self.cursor = Some(cursor);
        self.resolve_listed_files(files)
    }
    fn created(&mut self, item: BhpanItem, remaining: Vec<String>) {
        if remaining.is_empty() {
            self.creation = None;
            self.folder = Some(item.handle);
        } else {
            self.creation = Some((item.handle, remaining));
        }
    }
    async fn upload(
        &mut self,
        identity: Publication,
        path: PathBuf,
        before_commit: BeforeCommit<'_>,
    ) -> Result<RemoteCommit, RemoteError> {
        let folder = self.folder.as_ref().ok_or(RemoteError::Failed)?;
        let transfer = BhpanTransfer::new();
        let prepared = self
            .client
            .bhpan_prepare_upload(folder, path, &identity.file_name(), transfer.clone())
            .await
            .map_err(core_error)?;
        self.check_current()?;
        before_commit()?;
        let outcome = match tokio::time::timeout(
            UPLOAD_TIMEOUT,
            self.client.bhpan_commit_upload_version(&prepared.handle),
        )
        .await
        {
            Ok(result) => {
                self.check_current()?;
                result.map_err(core_error)?
            }
            Err(_elapsed) => {
                transfer.cancel();
                return Ok(RemoteCommit::OutcomeUnknown(None));
            }
        };
        Ok(match outcome {
            BhpanVersionUploadOutcome::Committed { version } => {
                RemoteCommit::Committed(self.object_key(&version))
            }
            BhpanVersionUploadOutcome::OutcomeUnknown { version } => {
                RemoteCommit::OutcomeUnknown(version.as_ref().map(|v| self.object_key(v)))
            }
        })
    }
}
#[async_trait]
impl SyncRemote for BhpanRemote<'_> {
    type Version = BhpanFileVersion;
    fn check_current(&self) -> Result<(), RemoteError> {
        if Binding::capture(self.client) != self.binding {
            return Err(RemoteError::Superseded);
        }
        let capabilities = self.client.bhpan_capabilities();
        if capabilities.direct_metadata != crate::domain::bhpan::BhpanCapability::Available
            || capabilities.object_transfer != crate::domain::bhpan::BhpanCapability::Available
        {
            return Err(RemoteError::Unverified);
        }
        Ok(())
    }
    fn publication(&self, version: &Self::Version) -> Publication {
        Publication::parse_file_name(&version.name).expect("目录与上传均已核对快照文件名")
    }
    fn same_version(&self, left: &Self::Version, right: &Self::Version) -> bool {
        self.object_key(left) == self.object_key(right)
    }
    fn object_key(&self, version: &Self::Version) -> String {
        serde_json::to_string(&(&version.docid, &version.rev, &version.name, version.bytes))
            .expect("字符串与字节数可序列化")
    }
    fn folder_cursor(&self) -> Option<FolderCursor> {
        self.cursor.clone()
    }
    fn cursor(&self, version: &Self::Version) -> Option<RemoteCursor> {
        let publication = self.publication(version);
        Some(RemoteCursor {
            device_id: publication.publisher,
            publication: publication.sequence,
            docid: version.docid.clone(),
            rev: version.rev.clone(),
            sha256: None,
        })
    }
    fn stray_count(&self) -> u32 {
        self.stray_count
    }
    async fn locate(
        &mut self,
        cached: Option<&FolderCursor>,
    ) -> Result<RemoteLocation<Vec<Self::Version>>, RemoteError> {
        self.creation = None;
        self.last_listed_files.clear();
        self.stray_count = 0;
        self.cursor = None;
        if let Some(cached) = cached {
            let attr = self.client.bhpan_dir_attribute_docid(&cached.docid).await;
            self.check_current()?;
            if let Ok(attr) = attr
                && attr.name == COMPONENTS[1]
            {
                let unchanged = attr.rev == cached.dir_rev;
                let cursor = FolderCursor {
                    docid: attr.id.clone(),
                    dir_rev: attr.rev.clone(),
                };
                if unchanged {
                    self.cursor = Some(cursor);
                    return Ok(RemoteLocation::Found(Vec::new()));
                }
                let item = self
                    .client
                    .bhpan_sync_folder(attr)
                    .await
                    .map_err(core_error)?;
                return self.list(item.handle, cursor).await;
            }
        }
        if let Some(handle) = self.folder.take() {
            let attr = self
                .client
                .bhpan_dir_attribute(&handle)
                .await
                .map_err(core_error)?;
            self.check_current()?;
            return self
                .list(
                    handle,
                    FolderCursor {
                        docid: attr.id,
                        dir_rev: attr.rev,
                    },
                )
                .await;
        }
        let result = self
            .client
            .bhpan_lookup_personal_path_complete(&COMPONENTS.map(str::to_owned))
            .await
            .map_err(core_error)?;
        self.check_current()?;
        match result {
            BhpanPathLookup::Found(item) => {
                if item.kind != BhpanItemKind::Folder {
                    return Err(RemoteError::Failed);
                }
                let docid = self
                    .client
                    .bhpan_item_locator(&item.handle)
                    .map_err(core_error)?;
                let dir_rev = item.rev.ok_or(RemoteError::Failed)?;
                self.list(item.handle, FolderCursor { docid, dir_rev })
                    .await
            }
            BhpanPathLookup::Missing { parent, remaining } => {
                self.creation = Some((parent.handle, remaining));
                Ok(RemoteLocation::Missing)
            }
            BhpanPathLookup::Unknown { .. } => Ok(RemoteLocation::Unknown),
        }
    }
    fn directory_target(&self) -> Option<String> {
        let (_, remaining) = self.creation.as_ref()?;
        if remaining.is_empty() {
            return None;
        }
        let length = COMPONENTS.len().checked_sub(remaining.len())? + 1;
        serde_json::to_string(&COMPONENTS[..length]).ok()
    }
    fn needs_locate_after_directory_create(&self) -> bool {
        self.creation.is_none()
    }
    async fn create_directory_once(
        &mut self,
        before_commit: BeforeCommit<'_>,
    ) -> Result<bool, RemoteError> {
        let (parent, remaining) = self.creation.as_ref().ok_or(RemoteError::Failed)?;
        let name = remaining.first().ok_or(RemoteError::Failed)?.clone();
        let next_remaining = remaining[1..].to_vec();
        let prepared = self
            .client
            .bhpan_prepare_write(BhpanWriteIntent::CreateFolder {
                parent: parent.clone(),
                name,
            })
            .await
            .map_err(core_error)?;
        self.check_current()?;
        before_commit()?;
        let receipt = self.client.bhpan_commit_write(&prepared.handle).await;
        self.check_current()?;
        let item = match receipt {
            Ok(receipt) => receipt.item,
            Err(error)
                if matches!(
                    error.code,
                    ErrorCode::OutcomeUnknown
                        | ErrorCode::Timeout
                        | ErrorCode::NetworkError
                        | ErrorCode::InvalidInput
                ) =>
            {
                None
            }
            Err(error) => return Err(core_error(error)),
        };
        let Some(item) = item else {
            let target = self.directory_target().ok_or(RemoteError::Failed)?;
            return match self.directory_exists(&target).await {
                Err(RemoteError::Core(_)) => Ok(false),
                result => result,
            };
        };
        self.created(item, next_remaining);
        Ok(true)
    }
    async fn directory_exists(&mut self, target: &str) -> Result<bool, RemoteError> {
        let components: Vec<String> =
            serde_json::from_str(target).map_err(|_| RemoteError::Failed)?;
        if components.is_empty()
            || components.len() > COMPONENTS.len()
            || !components
                .iter()
                .zip(COMPONENTS)
                .all(|(actual, expected)| actual == expected)
        {
            return Err(RemoteError::Failed);
        }
        let result = self
            .client
            .bhpan_lookup_personal_path_complete(&components)
            .await;
        self.check_current()?;
        if let BhpanPathLookup::Found(item) = result.map_err(core_error)?
            && item.kind == BhpanItemKind::Folder
        {
            let remaining = COMPONENTS[components.len()..]
                .iter()
                .map(|s| (*s).to_owned())
                .collect();
            self.created(item, remaining);
            return Ok(true);
        }
        Ok(false)
    }
    async fn read_version(&mut self, version: &Self::Version) -> Result<Vec<u8>, RemoteError> {
        if version.bytes > i64::from(scratch::LIMIT) {
            return Err(RemoteError::Core(UbaaError::invalid_input(
                "日程同步正文超过容量上限",
            )));
        }
        let size = usize::try_from(version.bytes).map_err(|_| RemoteError::Failed)?;
        if size <= MAX_SYNC_MEMORY_BYTES {
            let bytes = tokio::time::timeout(
                DOWNLOAD_TIMEOUT,
                self.client
                    .bhpan_download_bytes_sync(&version.docid, &version.rev, size),
            )
            .await
            .map_err(|_| {
                RemoteError::Core(UbaaError::new(
                    ErrorCode::Timeout,
                    ErrorKind::Network,
                    true,
                    "云盘同步下载超时",
                ))
            })?
            .map_err(core_error)?;
            self.check_current()?;
            if bytes.len() != size {
                return Err(RemoteError::Failed);
            }
            return Ok(bytes);
        }
        let root = self.scratch_root.to_path_buf();
        let scratch = tokio::task::spawn_blocking(move || Scratch::new(&root))
            .await
            .map_err(|_| RemoteError::Core(scratch::failed()))?
            .map_err(core_error)?;
        let transfer = BhpanTransfer::new();
        // 独占临时目录允许重命名交付，避免 Android 禁止的硬链接。
        let receipt = match tokio::time::timeout(
            DOWNLOAD_TIMEOUT,
            self.client.bhpan_download_file_version(
                version,
                scratch.path(),
                true,
                transfer.clone(),
            ),
        )
        .await
        {
            Ok(result) => result.map_err(core_error)?,
            Err(_elapsed) => {
                transfer.cancel();
                let _ = tokio::task::spawn_blocking(move || drop(scratch)).await;
                return Err(RemoteError::Core(UbaaError::new(
                    ErrorCode::Timeout,
                    ErrorKind::Network,
                    true,
                    "云盘同步下载超时",
                )));
            }
        };
        self.check_current()?;
        if receipt.version != *version {
            let _ = tokio::task::spawn_blocking(move || drop(scratch)).await;
            return Err(RemoteError::Failed);
        }
        tokio::task::spawn_blocking(move || {
            let bytes = std::fs::read(scratch.path());
            drop(scratch);
            bytes
        })
        .await
        .map_err(|_| RemoteError::Core(scratch::failed()))?
        .map_err(|_| RemoteError::Core(scratch::failed()))
    }
    async fn publish_once(
        &mut self,
        identity: Publication,
        body: &[u8],
        before_commit: BeforeCommit<'_>,
    ) -> Result<RemoteCommit, RemoteError> {
        let cursor = self.cursor.as_ref().ok_or(RemoteError::Failed)?;
        if body.len() <= MAX_SYNC_MEMORY_BYTES {
            let name = identity.file_name();
            self.check_current()?;
            before_commit()?;
            let result = tokio::time::timeout(
                UPLOAD_TIMEOUT,
                self.client.bhpan_upload_bytes_sync(
                    &cursor.docid,
                    &name,
                    body,
                    BhpanDupPolicy::Fail,
                    None,
                ),
            )
            .await;
            self.check_current()?;
            return match result {
                Ok(Ok((docid, rev))) => Ok(RemoteCommit::Committed(
                    serde_json::to_string(&(docid, rev, name, body.len()))
                        .expect("快照标识可序列化"),
                )),
                Ok(Err(error))
                    if !matches!(
                        error.code,
                        ErrorCode::OutcomeUnknown | ErrorCode::Timeout | ErrorCode::NetworkError
                    ) =>
                {
                    Err(core_error(error))
                }
                _ => Ok(RemoteCommit::OutcomeUnknown(None)),
            };
        }
        if self.folder.is_none() {
            let BhpanPathLookup::Found(item) = self
                .client
                .bhpan_lookup_personal_path_complete(&COMPONENTS.map(str::to_owned))
                .await
                .map_err(core_error)?
            else {
                return Err(RemoteError::Failed);
            };
            if self
                .client
                .bhpan_item_locator(&item.handle)
                .map_err(core_error)?
                != cursor.docid
            {
                return Err(RemoteError::Failed);
            }
            self.folder = Some(item.handle);
        }
        let root = self.scratch_root.to_path_buf();
        let owned_body = body.to_vec();
        let scratch = tokio::task::spawn_blocking(move || {
            let scratch = Scratch::new(&root)?;
            scratch.write(&owned_body)?;
            Ok::<_, UbaaError>(scratch)
        })
        .await
        .map_err(|_| RemoteError::Core(scratch::failed()))?
        .map_err(core_error)?;
        let path = scratch.path();
        let result = match self.upload(identity, path, before_commit).await {
            Err(RemoteError::Core(error))
                if matches!(
                    error.code,
                    ErrorCode::OutcomeUnknown | ErrorCode::Timeout | ErrorCode::NetworkError
                ) =>
            {
                Ok(RemoteCommit::OutcomeUnknown(None))
            }
            result => result,
        };
        let _ = tokio::task::spawn_blocking(move || drop(scratch)).await;
        result
    }
    async fn cleanup_old_own_snapshots(&mut self, publisher: uuid::Uuid, confirmed_sequence: u64) {
        let mut stale: Vec<_> = self
            .last_listed_files
            .iter()
            .filter(|(pub_, _)| pub_.publisher == publisher && pub_.sequence < confirmed_sequence)
            .map(|(pub_, handle)| (pub_.sequence, handle.clone()))
            .collect();
        stale.sort_by_key(|left| std::cmp::Reverse(left.0));
        for (sequence, handle) in stale
            .into_iter()
            .skip(RETAIN_OWN_SNAPSHOTS.saturating_sub(1))
            .take(MAX_CLEANUP_PER_RUN)
        {
            if self.check_current().is_err() {
                break;
            }
            let prepared = match self
                .client
                .bhpan_prepare_write(BhpanWriteIntent::Recycle { item: handle })
                .await
            {
                Ok(prepared) => prepared,
                Err(error) => {
                    tracing::debug!(sequence, code = ?error.code, "清理旧日程快照准备失败");
                    if matches!(
                        error.code,
                        ErrorCode::OutcomeUnknown | ErrorCode::Timeout | ErrorCode::NetworkError
                    ) {
                        break;
                    }
                    continue;
                }
            };
            if let Err(error) = self.client.bhpan_commit_write(&prepared.handle).await {
                tracing::debug!(sequence, code = ?error.code, "清理旧日程快照移入回收站失败");
                if matches!(
                    error.code,
                    ErrorCode::OutcomeUnknown | ErrorCode::Timeout | ErrorCode::NetworkError
                ) {
                    break;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::UbaaError;

    #[test]
    fn 云盘未验证路线按内部原因归约且真实权限错误保持原类型() {
        let mut unavailable = crate::features::bhpan::auth::unavailable();
        let actual_permission = UbaaError::new(
            unavailable.code,
            unavailable.kind,
            unavailable.retryable,
            unavailable.message.clone(),
        );
        let external: UbaaError =
            serde_json::from_value(serde_json::to_value(&unavailable).unwrap()).unwrap();
        unavailable.message = "合成的新展示文案".into();
        assert!(matches!(core_error(unavailable), RemoteError::Unverified));
        assert!(
            matches!(core_error(actual_permission.clone()), RemoteError::Core(error) if error == actual_permission)
        );
        assert!(
            matches!(core_error(external.clone()), RemoteError::Core(error) if error == external)
        );
    }

    #[test]
    fn 同步目录里的非快照杂散文件和子目录不会误报本机损坏() {
        use crate::facade::testing::PanicTransport;
        use crate::facade::testing::TestProbe;
        let root = ubaa_test_support::test_temp_dir("ubaa_remote_stray_files").unwrap();
        let client = UbaaClient::build_with_probe(
            PanicTransport,
            PanicTransport,
            crate::session::EncryptedFileSessionStore::fixture(&root).unwrap(),
            crate::connection::CachingGatewayProbe::with_default_ttl(Box::new(TestProbe::Fixed(
                crate::facade::NetworkState::Campus,
            ))
                as Box<dyn crate::connection::GatewayProbe>),
            (crate::facade::RawDiagnostics::default(), None, None),
        )
        .unwrap();
        let binding = Binding::capture(&client);
        let scratch = root.join("scratch");
        let mut remote = BhpanRemote::new(&client, binding, &scratch);
        let items = [
            BhpanItem {
                rev: None,
                handle: "dir-1".into(),
                name: "恢复副本".into(),
                kind: BhpanItemKind::Folder,
                scope: crate::domain::bhpan::BhpanScope::Personal,
                bytes: None,
                created_at: None,
                modified_at: None,
            },
            BhpanItem {
                rev: None,
                handle: "file-stray".into(),
                name: "00000000-0000-0000-0000-000000000000-1(1).json".into(),
                kind: BhpanItemKind::File,
                scope: crate::domain::bhpan::BhpanScope::Personal,
                bytes: Some(10),
                created_at: None,
                modified_at: None,
            },
        ];
        assert!(
            matches!(remote.resolve_listed_files(Vec::from(items)),Ok(RemoteLocation::Found(files)) if files.is_empty())
        );
        assert_eq!(remote.stray_count, 2);
        drop(remote);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}
