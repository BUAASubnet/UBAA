use crate::api::mirrors::{BhpanPermission, BhpanRootKind};
pub struct BridgeBhpanShareSettings {
    pub title: String,
    pub expires_at: String,
    pub password: String,
    pub keep_password: bool,
    pub limited_times: i64,
    pub permissions: Vec<BhpanPermission>,
}
#[derive(Clone, Copy, Debug)]
pub enum BridgeBhpanReadView {
    PersonalRoot,
    Roots,
    List,
    Recycle,
    OpenShare,
    CompleteList,
}
pub struct BridgeBhpanQuery {
    pub view: BridgeBhpanReadView,
    pub root: Option<BhpanRootKind>,
    pub target: Option<String>,
    pub link: Option<String>,
    pub password: Option<String>,
}
#[derive(Clone, Copy, Debug)]
pub enum BridgeBhpanMutationKind {
    CreateFolder,
    Rename,
    Move,
    Copy,
    Recycle,
    Restore,
    DeleteForever,
    CreateShare,
    UpdateShare,
    CancelShare,
    RestoreWithPolicy,
    RestoreRevision,
}
pub struct BridgeBhpanWrite {
    pub kind: BridgeBhpanMutationKind,
    pub target: String,
    pub name: Option<String>,
    pub destination: Option<String>,
    pub settings: Option<BridgeBhpanShareSettings>,
    pub policy: Option<BridgeBhpanDupPolicy>,
    pub rev: Option<String>,
}

#[derive(Clone, Copy, Debug)]
pub enum BridgeBhpanDupPolicy {
    Fail,
    Rename,
    Overwrite,
}

pub struct BridgeBhpanQuota {
    pub allocated_bytes: i64,
    pub used_bytes: i64,
}
pub struct BridgeBhpanRecycleRetention {
    pub admin_control: bool,
    pub days: i64,
}
pub struct BridgeBhpanRecyclePage {
    pub items: Vec<crate::api::mirrors::BhpanItem>,
    pub server_time: Option<i64>,
    pub start: u32,
    pub limit: u32,
    pub has_more: bool,
}
pub struct BridgeBhpanSearchHit {
    pub item: crate::api::mirrors::BhpanItem,
    pub parent_path: Option<String>,
}
pub struct BridgeBhpanSearchResult {
    pub hits: Vec<BridgeBhpanSearchHit>,
    pub total_hits: i64,
    /// 整数分页值原样返回。布尔标记用 0 和 1 表示。
    pub next: i64,
}
pub struct BridgeBhpanFileRevision {
    pub rev: String,
    pub name: String,
    pub size: i64,
    pub modified_at: i64,
    pub client_mtime: Option<i64>,
    pub editor: String,
}
