//! 北航云盘的安全领域投影。所有句柄只在签发客户端与当前会话内有效。
use super::{ConnectionMode, SecretValue};
use serde::{Deserialize, Serialize};

pub(crate) mod transfer;

/// 可浏览的文档库分类。
#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanRootKind {
    All,
    Personal,
    Shared,
    Department,
    Group,
}

/// 对象类型来自上游 size=-1 约定或文档库类型。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanItemKind {
    File,
    Folder,
}

/// 授权来源，临时授权值不跨出 Core。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, Hash, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanScope {
    Personal,
    ReceivedShare,
    Recycle,
}

/// 读取返回的对象，不以裸 docid 作为宿主操作权限。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanItem {
    pub rev: Option<String>,
    pub handle: String,
    pub name: String,
    pub kind: BhpanItemKind,
    pub scope: BhpanScope,
    pub bytes: Option<i64>,
    pub created_at: Option<i64>,
    pub modified_at: Option<i64>,
}

/// 来源没有分页结束证明时保留未知范围。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanListRange {
    Unknown,
    FirstHundred,
}

/// 当前请求取得的列表，不持久化临时授权。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanPage {
    pub items: Vec<BhpanItem>,
    pub range: BhpanListRange,
    pub route: ConnectionMode,
    pub fetched_at: i64,
}

/// 目标统计。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanSize {
    pub recycle_bytes: Option<i64>,
    pub folders: i64,
    pub files: i64,
    pub bytes: i64,
}

/// 分享允许的五项上游权限。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum BhpanPermission {
    Create,
    Modify,
    Download,
    Preview,
    Display,
}

/// 分享输入，密码在 Debug 和通用序列化中遮盖。
#[derive(Clone, Debug, Serialize)]
pub struct BhpanShareSettings {
    pub title: String,
    pub expires_at: String,
    pub password: SecretValue,
    pub keep_password: bool,
    pub limited_times: i64,
    pub permissions: Vec<BhpanPermission>,
}

impl BhpanShareSettings {
    /// 来源用此值表示访问次数不限。
    pub const UNLIMITED_TIMES: i64 = -1;
}

/// 分享的安全投影。链接与提取码只由显式交付方法取得。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanShare {
    pub path: Option<String>,
    pub accessed_times: Option<i64>,
    pub created_at: Option<String>,
    pub handle: String,
    pub title: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item_kind: Option<BhpanItemKind>,
    pub expires_at: String,
    pub password_required: bool,
    pub limited_times: i64,
    pub permissions: Vec<BhpanPermission>,
    pub can_update: bool,
}

/// 分享的显式交付内容（链接与可选提取码），不进入常规日志与列表序列化。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanShareDelivery {
    pub link: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extract_code: Option<String>,
}

/// 上传时的同名处理方式。回收站恢复仅支持失败或改名。
#[derive(Clone, Copy, Debug, Default, Eq, PartialEq)]
#[repr(u8)]
pub enum BhpanDupPolicy {
    #[default]
    Fail = 1,
    Rename = 2,
    Overwrite = 3,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanQuota {
    pub allocated: i64,
    pub used: i64,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanRecycleRetention {
    pub admincontrol: bool,
    /// -1 表示永久保留。
    pub days: i64,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanRecyclePage {
    pub items: Vec<BhpanItem>,
    pub server_time: Option<i64>,
    pub start: usize,
    pub limit: usize,
    pub has_more: bool,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanSearchHit {
    pub item: BhpanItem,
    pub parent_path: Option<String>,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanSearchResult {
    pub items: Vec<BhpanSearchHit>,
    pub hits: u64,
    /// 保留服务端分页值，不从命中数推算。
    pub next: serde_json::Value,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanDirAttribute {
    pub id: String,
    pub name: String,
    pub rev: String,
    pub modified: i64,
    pub modified_at: String,
}

#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanPathInfo {
    pub docid: String,
    pub name: String,
    pub rev: String,
    pub size: i64,
    pub modified: i64,
    pub client_mtime: i64,
}

impl BhpanPathInfo {
    #[must_use]
    pub const fn kind(&self) -> BhpanItemKind {
        if self.size == -1 {
            BhpanItemKind::Folder
        } else {
            BhpanItemKind::File
        }
    }
}

#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanFileRevision {
    pub rev: String,
    pub name: String,
    pub size: u64,
    pub modified: i64,
    pub client_mtime: i64,
    pub editor: serde_json::Value,
}

/// 一次性写入意图，输入只引用 Core 签发的对象句柄。
#[derive(Clone, Debug)]
pub enum BhpanWriteIntent {
    CreateFolder {
        parent: String,
        name: String,
    },
    Rename {
        item: String,
        name: String,
    },
    Move {
        item: String,
        destination: String,
    },
    Copy {
        item: String,
        destination: String,
    },
    Recycle {
        item: String,
    },
    Restore {
        item: String,
    },
    RestoreWithPolicy {
        item: String,
        policy: BhpanDupPolicy,
    },
    RestoreRevision {
        item: String,
        rev: String,
    },
    DeleteForever {
        item: String,
    },
    CreateShare {
        item: String,
        settings: BhpanShareSettings,
    },
    UpdateShare {
        share: String,
        settings: BhpanShareSettings,
    },
    CancelShare {
        share: String,
    },
}

/// 可以呈现给用户的一次性确认。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanPreparedWrite {
    pub handle: String,
    pub description: String,
    pub route: ConnectionMode,
}

/// 写入安全收据，新的对象身份在 Core 内保存，不公开传输凭据。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanWriteReceipt {
    pub item: Option<BhpanItem>,
    pub share: Option<BhpanShare>,
}

/// 实际实现与协议证据分别表达。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanCapabilities {
    pub direct_metadata: BhpanCapability,
    pub fast_upload: BhpanCapability,
    pub webvpn: BhpanCapability,
    pub object_transfer: BhpanCapability,
    pub conditional_replace: BhpanCapability,
    pub limitations: Vec<String>,
}

/// 下载授权的脱敏准备摘要，仅描述学校返回的目标，不发送对象请求。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanDownloadPreparation {
    pub host: String,
    pub port: u16,
    pub method: String,
    pub header_names: Vec<String>,
    pub batch: bool,
    pub destination_verified: bool,
}

/// 大文件摘要与上传阶段，只包含进度和安全状态。
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanTransferPhase {
    Queued,
    HashingMini,
    HashingFull,
    Checking,
    AwaitingConfirmation,
    Submitting,
    Completed,
    Cancelled,
    Failed,
    OutcomeUnknown,
    Blocked,
    Uploading,
    Downloading,
    Finalizing,
}
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanTransferProgress {
    pub phase: BhpanTransferPhase,
    pub bytes: i64,
    pub total: i64,
}

/// 能力的实现与协议证据状态。
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum BhpanCapability {
    Available,
    Unverified,
    Unavailable,
}

/// 文件已完整写入用户选择的位置，不包含下载授权。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct BhpanDownloadReceipt {
    pub bytes: i64,
    pub batch: bool,
}

mod version;
pub use version::*;
