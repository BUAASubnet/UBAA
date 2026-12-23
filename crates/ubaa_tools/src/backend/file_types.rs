use serde::{Deserialize, Serialize};
#[derive(schemars::JsonSchema, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FilesScope {
    Bhpan,
    CloudPrint,
    SpocFiles,
}
#[derive(schemars::JsonSchema, Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum FilesView {
    Directory,
    Shares,
    Trash,
    Documents,
    Scans,
    Courses,
    Assignments,
    AssignmentAttachment,
    AssignmentSubmission,
    Classroom,
}
#[derive(schemars::JsonSchema, Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct FileEntry {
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
    pub view: FilesView,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub course: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub share_link: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extract_code: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expires_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub limited_times: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub permissions: Option<Vec<String>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub has_extract_code: Option<bool>,
    pub available: bool,
}
pub struct FilesRequest {
    pub scope: FilesScope,
    pub view: Option<FilesView>,
    pub target: Option<FileEntry>,
}
#[derive(Serialize, Default)]
pub struct FilesPage {
    pub items: Vec<FileEntry>,
    pub partial: bool,
    pub stale: bool,
}
