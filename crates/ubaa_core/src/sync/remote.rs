//! 可变设备状态使用条件更新，密钥和历史分块只允许新建。
use super::FolderCursor;
use crate::{
    error::{ErrorCode, UbaaError},
    facade::{
        BhpanDupPolicy, BhpanItem, BhpanItemKind, BhpanPathLookup, BhpanWriteIntent, UbaaClient,
    },
};
use uuid::Uuid;

pub const STATE_PATH: &[&str] = &["UBAA", "sync", "state"];
pub const INDEX_PATH: &[&str] = &["UBAA", "sync", "ai_history", "indexes"];
pub const CHUNK_PATH: &[&str] = &["UBAA", "sync", "ai_history", "chunks"];

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum SyncRemoteError {
    VersionConflict,
    ObjectIncomplete,
    Core(UbaaError),
}

impl std::fmt::Display for SyncRemoteError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::VersionConflict => f.write_str("云盘文件版本冲突"),
            Self::ObjectIncomplete => f.write_str("云盘文件尚未完成登记"),
            Self::Core(error) => error.fmt(f),
        }
    }
}
impl std::error::Error for SyncRemoteError {}

impl From<UbaaError> for SyncRemoteError {
    fn from(error: UbaaError) -> Self {
        match error.diagnostic().reason.as_deref() {
            Some("bhpan_version_conflict") => Self::VersionConflict,
            Some("bhpan_object_incomplete") => Self::ObjectIncomplete,
            _ => Self::Core(error),
        }
    }
}
type Result<T> = std::result::Result<T, SyncRemoteError>;

#[derive(Clone, Debug, Eq, PartialEq)]
pub enum FolderLocation {
    Unchanged,
    Found(FolderCursor),
    Missing,
}

fn path(parts: &[&str]) -> Result<Vec<String>> {
    if parts.is_empty() {
        return Err(UbaaError::invalid_input("同步目录不能为空").into());
    }
    parts
        .iter()
        .map(|s| {
            UbaaClient::validate_bhpan_name(s)?;
            Ok((*s).to_owned())
        })
        .collect()
}

async fn folder(client: &UbaaClient, item: BhpanItem) -> Result<FolderCursor> {
    if item.kind != BhpanItemKind::Folder {
        return Err(UbaaError::invalid_input("同步路径被文件占用").into());
    }
    if let Some(dir_rev) = item.rev {
        return Ok(FolderCursor {
            docid: client.bhpan_item_locator(&item.handle)?,
            dir_rev,
        });
    }
    let attr = client.bhpan_dir_attribute(&item.handle).await?;
    Ok(FolderCursor {
        docid: attr.id,
        dir_rev: attr.rev,
    })
}

pub(crate) async fn personal_base(client: &UbaaClient) -> Result<String> {
    let root = client
        .bhpan_personal_root()
        .await?
        .items
        .into_iter()
        .next()
        .ok_or_else(|| UbaaError::upstream_changed("个人目录缺失"))?;
    let base = client.bhpan_convert_path(&root.handle).await?;
    Ok(base)
}

/// 目录版本在列举前取得，避免把列举期间的写入算入已读版本。
/// # Errors
/// 路径无效、认证失败或目录读取不完整时失败。
pub async fn locate_folder_fast(
    client: &UbaaClient,
    path_components: &[&str],
    cached_folder: Option<&FolderCursor>,
) -> Result<FolderLocation> {
    let parts = path(path_components)?;
    if let Some(cached) = cached_folder {
        match client.bhpan_dir_attribute_docid(&cached.docid).await {
            Ok(attr) if parts.last() == Some(&attr.name) => {
                if attr.rev == cached.dir_rev {
                    return Ok(FolderLocation::Unchanged);
                }
                return Ok(FolderLocation::Found(FolderCursor {
                    docid: attr.id,
                    dir_rev: attr.rev,
                }));
            }
            Err(e) if e.diagnostic().status != Some(404) => return Err(e.into()),
            _ => {}
        }
    }
    let base = personal_base(client).await?;
    let namepath = format!("{}/{}", base.trim_end_matches('/'), parts.join("/"));
    match client.bhpan_info_by_path(&namepath).await {
        Ok(info) if info.kind() == BhpanItemKind::Folder && parts.last() == Some(&info.name) => {
            Ok(FolderLocation::Found(FolderCursor {
                docid: info.docid,
                dir_rev: info.rev,
            }))
        }
        Err(e) if e.diagnostic().status != Some(404) => Err(e.into()),
        _ => match client.bhpan_lookup_personal_path_complete(&parts).await? {
            BhpanPathLookup::Found(item) => Ok(FolderLocation::Found(folder(client, item).await?)),
            BhpanPathLookup::Missing { .. } => Ok(FolderLocation::Missing),
            BhpanPathLookup::Unknown { .. } => {
                Err(UbaaError::upstream_changed("未能完整读取同步目录").into())
            }
        },
    }
}

/// 逐级创建，每一级最多写入一次。回执不确定时先只读核对该级路径。
/// # Errors
/// 目标冲突、创建失败或无法核实结果时停止。
pub async fn ensure_folder_path(
    client: &UbaaClient,
    path_components: &[&str],
) -> Result<FolderCursor> {
    let parts = path(path_components)?;
    let (mut parent, remaining) = match client.bhpan_lookup_personal_path_complete(&parts).await? {
        BhpanPathLookup::Found(item) => return folder(client, item).await,
        BhpanPathLookup::Missing { parent, remaining } => (parent, remaining),
        BhpanPathLookup::Unknown { .. } => {
            return Err(UbaaError::upstream_changed("未能完整读取同步目录").into());
        }
    };
    let start = parts.len() - remaining.len();
    for (index, name) in remaining.into_iter().enumerate() {
        let prepared = client
            .bhpan_prepare_write(BhpanWriteIntent::CreateFolder {
                parent: parent.handle,
                name,
            })
            .await?;
        let error = match client.bhpan_commit_write(&prepared.handle).await {
            Ok(receipt) => {
                if let Some(item) = receipt.item {
                    parent = item;
                    continue;
                }
                UbaaError::outcome_unknown("未取得同步目录创建回执")
            }
            Err(e)
                if matches!(
                    e.code,
                    ErrorCode::InvalidInput
                        | ErrorCode::OutcomeUnknown
                        | ErrorCode::NetworkError
                        | ErrorCode::Timeout
                ) =>
            {
                e
            }
            Err(e) => return Err(e.into()),
        };
        match client
            .bhpan_lookup_personal_path_complete(&parts[..=start + index])
            .await?
        {
            BhpanPathLookup::Found(item) if item.kind == BhpanItemKind::Folder => parent = item,
            _ => return Err(error.into()),
        }
    }
    folder(client, parent).await
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ListedSyncObject {
    pub device_id: Uuid,
    /// 固定文件名不含发布序号，使用 0，版本比较以 rev 为准。
    pub publication: u64,
    pub docid: String,
    pub rev: String,
    pub name: String,
    pub size: i64,
}

pub(crate) fn identity(name: &str) -> Option<(&str, Uuid, u64)> {
    let (prefix, rest) = name.split_once('_')?;
    let (stem, extension) = rest.split_once('.')?;
    match prefix {
        "key" if extension == "json" => {}
        "idx" | "chk" | "priv" | "sec" if extension == "enc" => {}
        "pref" if extension == "json.gz" && !stem.contains('_') => {}
        "aimem" | "sched" if matches!(extension, "json" | "json.gz" | "enc") => {}
        _ => return None,
    }
    let (device, publication) = if let Some((device, seq)) = stem.split_once('_') {
        if seq.len() != 20 || !seq.bytes().all(|c| c.is_ascii_digit()) {
            return None;
        }
        (device, seq.parse::<u64>().ok().filter(|n| *n > 0)?)
    } else {
        (stem, 0)
    };
    let id = Uuid::parse_str(device).ok()?;
    (!id.is_nil() && id.simple().to_string() == device).then_some((prefix, id, publication))
}

/// 其他同步域的合法文件不计入杂项。
/// # Errors
/// 列举失败时不交付部分结果。
pub async fn list_domain_objects(
    client: &UbaaClient,
    folder_docid: &str,
    prefix: &str,
) -> Result<(Vec<ListedSyncObject>, u32)> {
    let mut objects = Vec::new();
    let mut stray_count = 0u32;
    for item in client.bhpan_list_complete_docid(folder_docid).await? {
        let (Some((domain, device_id, publication)), Some(size)) =
            (identity(&item.name), item.bytes)
        else {
            stray_count = stray_count.saturating_add(1);
            continue;
        };
        if domain == prefix {
            objects.push(ListedSyncObject {
                device_id,
                publication,
                docid: item.docid,
                rev: item.rev,
                name: item.name,
                size,
            });
        }
    }
    Ok((objects, stray_count))
}

/// # Errors
/// 指定版本不可读或超过内存上限时失败。
pub async fn download_object(
    client: &UbaaClient,
    docid: &str,
    rev: &str,
    max_bytes: usize,
) -> Result<Vec<u8>> {
    Ok(client
        .bhpan_download_bytes_sync(docid, rev, max_bytes)
        .await?)
}

/// # Errors
/// 基版冲突、正文超限或上传失败时返回错误，不重试。
pub async fn upload_state_object(
    client: &UbaaClient,
    folder_docid: &str,
    name: &str,
    bytes: &[u8],
    existing_cursor: Option<(&str, &str)>,
    force_overwrite: bool,
) -> Result<(String, String)> {
    upload_state_object_tracked(
        client,
        folder_docid,
        name,
        bytes,
        existing_cursor,
        force_overwrite,
        |_, _| Ok(()),
    )
    .await
}

pub(crate) async fn upload_state_object_tracked(
    client: &UbaaClient,
    folder_docid: &str,
    name: &str,
    bytes: &[u8],
    existing_cursor: Option<(&str, &str)>,
    force_overwrite: bool,
    on_begin: impl FnOnce(&str, &str) -> crate::error::Result<()>,
) -> Result<(String, String)> {
    let (target, name, policy, base) = match existing_cursor {
        Some((file, rev)) if !force_overwrite => (file, "", BhpanDupPolicy::Fail, Some(rev)),
        _ => (folder_docid, name, BhpanDupPolicy::Overwrite, None),
    };
    Ok(client
        .bhpan_upload_tracked(target, name, bytes, policy, base, on_begin)
        .await?)
}

/// # Errors
/// 同名冲突、正文超限或上传失败时返回错误，不重试。
pub async fn upload_immutable_object(
    client: &UbaaClient,
    folder_docid: &str,
    name: &str,
    bytes: &[u8],
) -> Result<(String, String)> {
    Ok(client
        .bhpan_upload_bytes_sync(folder_docid, name, bytes, BhpanDupPolicy::Fail, None)
        .await?)
}
