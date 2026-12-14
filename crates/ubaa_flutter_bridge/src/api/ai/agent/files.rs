use serde::{Deserialize, Serialize};
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeFilesScope {
    Bhpan,
    CloudPrint,
    SpocFiles,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeFilesView {
    Directory,
    Shares,
    Trash,
    Documents,
    Scans,
    Courses,
    Assignments,
    Classroom,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeFilesAction {
    Download,
    DownloadSubmission,
    Upload,
    SubmitAssignment,
    Preview,
    Open,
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
    CopyLink,
    SaveReceived,
    DownloadReceived,
    PrintSubmit,
    PrintCancel,
    ExportPpt,
    DeleteScan,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeFileEntry {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub route: Option<String>,
    pub id: String,
    pub parent: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub directory: Option<String>,
    pub name: String,
    pub folder: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub size: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub updated_at: Option<String>,
    pub kind: String,
    pub view: BridgeFilesView,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub course: Option<String>,
    pub available: bool,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeMoveReceipt {
    pub handle: String,
    pub name: String,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeFilesRequest {
    pub moved: Option<BridgeMoveReceipt>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub scope: Option<BridgeFilesScope>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view: Option<BridgeFilesView>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target: Option<BridgeFileEntry>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub destination: Option<BridgeFileEntry>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub action: Option<BridgeFilesAction>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub check: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub refresh: Option<bool>,
}
#[derive(Serialize)]
pub struct BridgeFilesPage {
    pub items: Vec<BridgeFileEntry>,
    pub partial: bool,
    pub stale: bool,
}
