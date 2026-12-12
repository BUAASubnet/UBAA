use super::{
    Binding,
    scratch::{self, Scratch},
};
use crate::{
    agenda::sync::{
        coordinator::{BeforeCommit, RemoteCommit, RemoteError, RemoteLocation, SyncRemote},
        publication::Publication,
    },
    domain::bhpan::{
        BhpanFileVersion, BhpanItem, BhpanItemKind, BhpanPathLookup, BhpanVersionUploadOutcome,
        BhpanWriteIntent,
    },
    error::{ErrorCode, ErrorKind, UbaaError},
    facade::{UbaaClient, bhpan::BhpanTransfer},
};
use async_trait::async_trait;
use std::{
    collections::{BTreeMap, BTreeSet, HashMap},
    path::{Path, PathBuf},
    time::Duration,
};

mod ai;
pub use ai::{AiRemoteError, AiSnapshotFiles, AiSnapshotRemote};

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
    components: [&'static str; 2],
    names_only: bool,
    scratch_root: &'a Path,
    creation: Option<(String, Vec<String>)>,
    folder: Option<String>,
    known_versions: HashMap<(String, Option<u64>), BhpanFileVersion>,
    last_listed_files: Vec<(Publication, String)>,
    last_published_name: Option<String>,
}
impl<'a> BhpanRemote<'a> {
    pub(super) fn new(client: &'a UbaaClient, binding: Binding, scratch_root: &'a Path) -> Self {
        Self {
            client,
            binding,
            components: COMPONENTS,
            names_only: false,
            scratch_root,
            creation: None,
            folder: None,
            known_versions: HashMap::new(),
            last_listed_files: Vec::new(),
            last_published_name: None,
        }
    }
    async fn resolve_listed_files(
        &mut self,
        folder_handle: String,
        files: Vec<BhpanItem>,
    ) -> Result<RemoteLocation<Vec<BhpanFileVersion>>, RemoteError> {
        let mut publications = BTreeMap::new();
        for file in files {
            if file.kind != BhpanItemKind::File {
                return Err(RemoteError::Failed);
            }
            let identity =
                Publication::parse_file_name(&file.name).map_err(|_| RemoteError::Failed)?;
            if publications.insert(identity, file).is_some() {
                return Err(RemoteError::Failed);
            }
        }
        self.last_listed_files = publications
            .iter()
            .map(|(identity, file)| (*identity, file.handle.clone()))
            .collect();
        if self.names_only {
            self.folder = Some(folder_handle);
            return Ok(RemoteLocation::Found(Vec::new()));
        }
        let mut publishers = BTreeSet::new();
        let mut versions = Vec::new();
        for (identity, file) in publications.into_iter().rev() {
            if !publishers.insert(identity.publisher) {
                continue;
            }
            let is_just_published = self
                .last_published_name
                .as_ref()
                .is_some_and(|name| name == &file.name);
            let cache_key = (file.name.clone(), file.bytes);
            let version =
                if !is_just_published && let Some(cached) = self.known_versions.get(&cache_key) {
                    cached.clone()
                } else {
                    let version = self
                        .client
                        .bhpan_file_version(&file.handle, None)
                        .await
                        .map_err(core_error)?;
                    self.check_current()?;
                    if version.name != file.name {
                        return Err(RemoteError::Failed);
                    }
                    self.known_versions.insert(cache_key, version.clone());
                    version
                };
            versions.push(version);
        }
        self.folder = Some(folder_handle);
        Ok(RemoteLocation::Found(versions))
    }
    async fn upload(
        &mut self,
        identity: Publication,
        path: PathBuf,
        before_commit: BeforeCommit<'_>,
    ) -> Result<RemoteCommit<BhpanFileVersion>, RemoteError> {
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
            BhpanVersionUploadOutcome::Committed { version } => RemoteCommit::Committed(version),
            BhpanVersionUploadOutcome::OutcomeUnknown { version } => {
                RemoteCommit::OutcomeUnknown(version)
            }
        })
    }
}
#[async_trait]
impl SyncRemote for BhpanRemote<'_> {
    type Version = BhpanFileVersion;
    fn check_current(&self) -> Result<(), RemoteError> {
        self.client
            .runtime_for(crate::domain::ConnectionMode::Direct)
            .ensure_primary_client()
            .map_err(core_error)?;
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
    async fn locate(&mut self) -> Result<RemoteLocation<Vec<Self::Version>>, RemoteError> {
        let cached_folder = self.folder.take();
        self.creation = None;
        self.last_listed_files.clear();
        if let Some(folder_handle) = cached_folder {
            match self.client.bhpan_list_complete(&folder_handle).await {
                Ok(files) => {
                    self.check_current()?;
                    return self.resolve_listed_files(folder_handle, files).await;
                }
                Err(error) if error.code == ErrorCode::InvalidInput => {}
                Err(error) => return Err(core_error(error)),
            }
        }
        let result = self
            .client
            .bhpan_lookup_personal_path_complete(&self.components.map(str::to_owned))
            .await
            .map_err(core_error)?;
        self.check_current()?;
        match result {
            BhpanPathLookup::Found(item) => {
                if item.kind != BhpanItemKind::Folder {
                    return Err(RemoteError::Failed);
                }
                let files = self
                    .client
                    .bhpan_list_complete(&item.handle)
                    .await
                    .map_err(core_error)?;
                self.check_current()?;
                self.resolve_listed_files(item.handle, files).await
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
        let length = self.components.len().checked_sub(remaining.len())? + 1;
        serde_json::to_string(&self.components[..length]).ok()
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
        match receipt {
            Ok(receipt) => {
                if let Some(item) = receipt.item {
                    if next_remaining.is_empty() {
                        self.creation = None;
                        self.folder = Some(item.handle);
                    } else {
                        self.creation = Some((item.handle, next_remaining));
                    }
                    Ok(true)
                } else {
                    Ok(false)
                }
            }
            Err(error)
                if matches!(
                    error.code,
                    ErrorCode::OutcomeUnknown | ErrorCode::Timeout | ErrorCode::NetworkError
                ) =>
            {
                Ok(false)
            }
            Err(error) => Err(core_error(error)),
        }
    }
    async fn directory_exists(&mut self, target: &str) -> Result<bool, RemoteError> {
        let components: Vec<String> =
            serde_json::from_str(target).map_err(|_| RemoteError::Failed)?;
        if components.is_empty()
            || components.len() > self.components.len()
            || !components
                .iter()
                .zip(self.components)
                .all(|(actual, expected)| actual == expected)
        {
            return Err(RemoteError::Failed);
        }
        let result = self
            .client
            .bhpan_lookup_personal_path_complete(&components)
            .await;
        self.check_current()?;
        Ok(matches!(result.map_err(core_error)?,
            BhpanPathLookup::Found(item) if item.kind == BhpanItemKind::Folder))
    }
    async fn read_version(&mut self, version: &Self::Version) -> Result<Vec<u8>, RemoteError> {
        if version.bytes > scratch::LIMIT {
            return Err(RemoteError::Core(UbaaError::invalid_input(
                "日程同步正文超过容量上限",
            )));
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
    ) -> Result<RemoteCommit<Self::Version>, RemoteError> {
        self.last_published_name = Some(identity.file_name());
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

    #[tokio::test]
    async fn 同步目录里的非快照杂散文件和子目录不会误报本机损坏() {
        struct UnusedTransport;
        #[async_trait::async_trait]
        impl crate::ports::HttpTransport for UnusedTransport {
            async fn execute(
                &self,
                _: crate::ports::HttpRequest,
            ) -> crate::error::Result<crate::ports::HttpResponse> {
                unreachable!()
            }
        }
        struct UnusedProbe;
        impl crate::connection::GatewayProbe for UnusedProbe {
            fn probe(&self, _: std::time::Duration) -> crate::connection::NetworkState {
                crate::connection::NetworkState::Campus
            }
        }
        let root = crate::test_tmp::test_temp_dir("ubaa_remote_stray_files").unwrap();
        let config = crate::config::RouteConfig::default();
        let client = UbaaClient::build_with_probe(
            UnusedTransport,
            UnusedTransport,
            crate::session::FileSessionStore::new(&root).unwrap(),
            config,
            crate::connection::CachingGatewayProbe::with_default_ttl(
                Box::new(UnusedProbe) as Box<dyn crate::connection::GatewayProbe>
            ),
            (crate::facade::RawDiagnostics::default(), None, None),
        )
        .unwrap();
        let binding = Binding::capture(&client);
        let scratch = root.join("scratch");
        let mut remote = BhpanRemote::new(&client, binding, &scratch);
        let items = [
            BhpanItem {
                handle: "dir-1".into(),
                name: "恢复副本".into(),
                kind: BhpanItemKind::Folder,
                scope: crate::domain::bhpan::BhpanScope::Personal,
                bytes: None,
                created_at: None,
                modified_at: None,
            },
            BhpanItem {
                handle: "file-stray".into(),
                name: "00000000-0000-0000-0000-000000000000-1(1).json".into(),
                kind: BhpanItemKind::File,
                scope: crate::domain::bhpan::BhpanScope::Personal,
                bytes: Some(10),
                created_at: None,
                modified_at: None,
            },
        ];
        let folder_result = remote
            .resolve_listed_files("folder-1".into(), vec![items[0].clone()])
            .await;
        assert!(matches!(folder_result, Err(RemoteError::Failed)));
        let stray_result = remote
            .resolve_listed_files("folder-1".into(), vec![items[1].clone()])
            .await;
        assert!(matches!(stray_result, Err(RemoteError::Failed)));
        drop(remote);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}
