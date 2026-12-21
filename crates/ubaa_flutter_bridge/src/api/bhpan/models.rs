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
}
pub struct BridgeBhpanWrite {
    pub kind: BridgeBhpanMutationKind,
    pub target: String,
    pub name: Option<String>,
    pub destination: Option<String>,
    pub settings: Option<BridgeBhpanShareSettings>,
}
