//! 助手使用独立目录，只搬运密文。分页、指定版本下载和不可变发布与日程共用。
use super::{
    BhpanFileVersion, BhpanRemote, BhpanWriteIntent, Binding, Publication, RemoteCommit,
    RemoteError, RemoteLocation, SyncRemote,
};
use crate::facade::{SharedAccountGuard, UbaaClient};
use std::{
    collections::{BTreeMap, BTreeSet},
    path::Path,
};

#[derive(Debug, Clone, Copy, Eq, PartialEq)]
pub enum AiRemoteError {
    Unavailable,
    Superseded,
    OutcomeUnknown,
}
impl From<RemoteError> for AiRemoteError {
    fn from(value: RemoteError) -> Self {
        match value {
            RemoteError::Superseded => Self::Superseded,
            RemoteError::Core(_)
            | RemoteError::Unverified
            | RemoteError::Failed
            | RemoteError::Local(_) => Self::Unavailable,
        }
    }
}

#[derive(Default)]
pub struct AiSnapshotFiles {
    /// 完整列举确认缺失的第一级路径，不能据网络错误创建目录。
    pub missing: Option<usize>,
    pub files: BTreeSet<String>,
}

impl AiSnapshotFiles {
    /// 与完整分页发现使用同一设备发布编号格式。
    /// # Errors
    /// 发布设备或序号无效。
    pub fn publication_name(publisher: &str, sequence: i64) -> Result<String, AiRemoteError> {
        let publisher = uuid::Uuid::parse_str(publisher).map_err(|_| AiRemoteError::Unavailable)?;
        if publisher.is_nil() || sequence <= 0 {
            return Err(AiRemoteError::Unavailable);
        }
        Ok(Publication {
            publisher,
            sequence: sequence.cast_unsigned(),
        }
        .file_name())
    }
}

pub struct AiSnapshotRemote<'a> {
    remote: BhpanRemote<'a>,
    guard: &'a SharedAccountGuard,
    verified: BTreeMap<String, BhpanFileVersion>,
}
type Check<'a> = &'a (dyn Fn() -> bool + Sync);
fn permit(check: Check<'_>) -> Result<(), RemoteError> {
    check().then_some(()).ok_or(RemoteError::Superseded)
}

impl<'a> AiSnapshotRemote<'a> {
    /// 只在用户启用后调用；绑定当前直连客户端及其已核实身份。
    /// # Errors
    /// 路线、材料域、代次或实际账号无法核对。
    pub async fn connect(
        client: &'a UbaaClient,
        guard: &'a SharedAccountGuard,
        owner: &str,
        scratch: &'a Path,
    ) -> Result<Self, AiRemoteError> {
        let current = client
            .shared_account_guard()
            .ok_or(AiRemoteError::Superseded)?;
        if owner.trim().is_empty()
            || guard
                .account_identity()
                .is_some_and(|expected| !expected.eq_ignore_ascii_case(owner))
            || !current.same_scope(guard)
            || current
                .account_identity()
                .is_some_and(|name| !name.eq_ignore_ascii_case(owner))
        {
            return Err(AiRemoteError::Superseded);
        }
        guard.check().map_err(|_| AiRemoteError::Superseded)?;
        client
            .agenda_sync_scope()
            .map_err(|_| AiRemoteError::Unavailable)?;
        let route = client
            .verify_bhpan_owner(owner)
            .await
            .map_err(|_| AiRemoteError::Superseded)?;
        if route.resolution.mode != crate::domain::ConnectionMode::Direct {
            return Err(AiRemoteError::Superseded);
        }
        let mut remote = BhpanRemote::new(client, Binding::capture(client), scratch);
        remote.names_only = true;
        remote.components = ["UBAA", "ai_snapshots"];
        let value = Self {
            remote,
            guard,
            verified: BTreeMap::new(),
        };
        value.check()?;
        Ok(value)
    }
    fn check(&self) -> Result<(), AiRemoteError> {
        self.guard.check().map_err(|_| AiRemoteError::Superseded)?;
        if !self
            .remote
            .client
            .shared_account_guard()
            .is_some_and(|g| g.same_scope(self.guard))
        {
            return Err(AiRemoteError::Superseded);
        }
        self.remote.check_current().map_err(Into::into)
    }
    /// 只列出名称，回读时不重复下载旧快照。已核实的版本保留至回收前再次比对。
    /// # Errors
    /// 目录不明确或快照名无效。
    pub async fn list(&mut self) -> Result<AiSnapshotFiles, AiRemoteError> {
        self.check()?;
        let mut result = AiSnapshotFiles::default();
        match self.remote.locate().await? {
            RemoteLocation::Found(_) => {
                result.files = self
                    .remote
                    .last_listed_files
                    .iter()
                    .map(|(id, _)| id.file_name())
                    .collect();
            }
            RemoteLocation::Missing => {
                let (_, remaining) = self
                    .remote
                    .creation
                    .as_ref()
                    .ok_or(AiRemoteError::Unavailable)?;
                result.missing = Some(self.remote.components.len() + 1 - remaining.len());
            }
            RemoteLocation::Unknown => return Err(AiRemoteError::Unavailable),
        }
        self.check()?;
        Ok(result)
    }
    /// 按本轮完整列举得到的句柄读取单个版本。
    /// # Errors
    /// 版本失效或下载失败。
    pub async fn fetch(&mut self, name: &str) -> Result<Vec<u8>, AiRemoteError> {
        self.check()?;
        let (_, handle) = self
            .remote
            .last_listed_files
            .iter()
            .find(|(id, _)| id.file_name() == name)
            .ok_or(AiRemoteError::Unavailable)?;
        let version = self
            .remote
            .client
            .bhpan_file_version(handle, None)
            .await
            .map_err(|_| AiRemoteError::Unavailable)?;
        if version.name != name {
            return Err(AiRemoteError::Unavailable);
        }
        self.check()?;
        let bytes = self.remote.read_version(&version).await?;
        self.check()?;
        self.verified.insert(version.name.clone(), version);
        Ok(bytes)
    }
    /// 仅创建上次完整定位确认缺少的一级目录。
    /// # Errors
    /// 确认撤销、准备失败或写入结果待核对。
    pub async fn create(&mut self, check: Check<'_>) -> Result<(), AiRemoteError> {
        self.check()?;
        if !self.remote.create_directory_once(&|| permit(check)).await? {
            return Err(AiRemoteError::OutcomeUnknown);
        }
        self.check()
    }
    /// 上传一次。调用方还须从新列表读回相同密文。
    /// # Errors
    /// 文件名不合法、授权失效、上传失败或结果未知。
    pub async fn publish(
        &mut self,
        name: &str,
        body: &[u8],
        check: Check<'_>,
    ) -> Result<(), AiRemoteError> {
        self.check()?;
        let identity =
            Publication::parse_file_name(name).map_err(|_| AiRemoteError::Unavailable)?;
        match self
            .remote
            .publish_once(identity, body, &|| permit(check))
            .await?
        {
            RemoteCommit::Committed(v) if v.name == name => self.check(),
            RemoteCommit::Committed(_) | RemoteCommit::OutcomeUnknown(_) => {
                Err(AiRemoteError::OutcomeUnknown)
            }
        }
    }
    /// 只回收上次读取且版本未变的指定快照。调用方须先认证密文。
    /// # Errors
    /// 对象已更改、授权失效或提交结果未知。
    pub async fn recycle(&mut self, name: &str, check: Check<'_>) -> Result<(), AiRemoteError> {
        self.check()?;
        let expected = self.verified.get(name).ok_or(AiRemoteError::Unavailable)?;
        let (_, handle) = self
            .remote
            .last_listed_files
            .iter()
            .find(|(id, _)| id.file_name() == name)
            .ok_or(AiRemoteError::Unavailable)?;
        let client = self.remote.client;
        let version = client
            .bhpan_file_version(handle, None)
            .await
            .map_err(|_| AiRemoteError::Unavailable)?;
        if !self.remote.same_version(expected, &version) {
            return Err(AiRemoteError::Superseded);
        }
        let prepared = client
            .bhpan_prepare_write(BhpanWriteIntent::Recycle {
                item: handle.clone(),
            })
            .await
            .map_err(|_| AiRemoteError::Unavailable)?;
        self.check()?;
        permit(check)?;
        client
            .bhpan_commit_write(&prepared.handle)
            .await
            .map_err(|error| {
                if matches!(
                    error.code,
                    super::ErrorCode::OutcomeUnknown
                        | super::ErrorCode::Timeout
                        | super::ErrorCode::NetworkError
                ) {
                    AiRemoteError::OutcomeUnknown
                } else {
                    AiRemoteError::Unavailable
                }
            })?;
        self.check()
    }
}
