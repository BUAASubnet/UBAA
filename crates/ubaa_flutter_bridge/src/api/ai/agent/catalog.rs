use super::types::BridgeAgentConfirmation;
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeCatalogScope {
    Courses,
    Grades,
    Credits,
    BoyaAvailable,
    BoyaEnrolled,
    BoyaProgress,
    Evaluations,
    CourseMaterials,
    Profile,
    CampusCard,
    Network,
    UnreadMailCount,
    ExerciseProgress,
    CampusGuide,
    AppStatus,
    Finance,
    Fitness,
    Bhpan,
    CloudPrint,
    SpocFiles,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeCatalogView {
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
pub enum BridgeCatalogAction {
    BoyaSelect,
    BoyaDrop,
    BoyaSignin,
    BoyaSignout,
    SubmitEvaluation,
    ClassroomQrSignin,
    ExerciseCheckin,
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
    OpenPage,
    UpdateSetting,
    ExportIcs,
    OpenLiveOrReplay,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeCatalogInput {
    Photo,
    Scan,
    File,
    PrintDocument,
    Share,
}

#[derive(Serialize, Deserialize)]
pub struct BridgeCatalogRequest {
    pub input: Option<BridgeCatalogInput>,
    pub scope: Option<BridgeCatalogScope>,
    pub action: Option<BridgeCatalogAction>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub view: Option<BridgeCatalogView>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_terms: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fit_free: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub refresh: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub check: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub route: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub detail: Option<bool>,
    pub target: Option<String>,
    pub destination: Option<String>,
    pub name: Option<String>,
    pub page: Option<String>,
    pub setting: Option<String>,
    pub value: Option<String>,
    pub from: Option<String>,
    pub through: Option<String>,
    pub include_completed: Option<bool>,
    pub session: Option<String>,
}
#[derive(Serialize)]
pub struct BridgeCatalogRow {
    pub key: String,
    pub title: String,
    pub summary: String,
    pub folder: bool,
}
#[derive(Serialize)]
pub struct BridgeCatalogPage {
    pub items: Vec<BridgeCatalogRow>,
    pub partial: bool,
    pub stale: bool,
}
pub struct BridgeCatalogPrepared {
    pub request: BridgeCatalogRequest,
    pub key: String,
    pub effect: String,
    pub route: String,
    pub confirmation: BridgeAgentConfirmation,
    pub host_resource_token: String,
}
