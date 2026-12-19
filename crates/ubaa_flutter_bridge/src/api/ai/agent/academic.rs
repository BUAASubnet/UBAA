use super::files::BridgeFileEntry;
use serde::{Deserialize, Serialize};
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeAcademicScope {
    Courses,
    Grades,
    Credits,
    BoyaAvailable,
    BoyaEnrolled,
    BoyaProgress,
    Evaluations,
    CourseMaterials,
}
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeAcademicAction {
    BoyaSelect,
    BoyaDrop,
    BoyaSignin,
    BoyaSignout,
    SubmitEvaluation,
    ClassroomQrSignin,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeAcademicTarget {
    pub key: String,
    pub route: String,
    pub title: String,
    pub course_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub record_id: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selection: Option<String>,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeAcademicRequest {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub scope: Option<BridgeAcademicScope>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_terms: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fit_free: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub folder: Option<BridgeFileEntry>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub action: Option<BridgeAcademicAction>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target: Option<BridgeAcademicTarget>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub check: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub refresh: Option<bool>,
}
#[derive(Serialize)]
pub struct BridgeCourseFact {
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub teacher: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credits: Option<f64>,
}
#[derive(Serialize)]
pub struct BridgeGradeFact {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub course_type: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub course: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credit: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub score: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpa: Option<String>,
}
#[derive(Serialize)]
pub struct BridgeGradeTotals {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub arithmetic_average: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    pub course_count: u32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub total_credits: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpa: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub weighted_average: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub gpa_credits: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub average_credits: Option<f64>,
}
#[derive(Serialize)]
pub struct BridgeBoyaFact {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selectable: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub already_selected: Option<bool>,
    pub target: BridgeAcademicTarget,
    pub title: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub category: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub start: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end: Option<String>,
    pub campus: Vec<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub location: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub capacity: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selected: Option<i32>,
    pub state: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub checkin: Option<i32>,
}
#[derive(Serialize)]
pub struct BridgeBoyaProgress {
    pub category: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub completed: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub required: Option<i32>,
}
#[derive(Serialize)]
pub struct BridgeEvaluationFact {
    pub target: BridgeAcademicTarget,
    pub course: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub teacher: Option<String>,
    pub evaluated: bool,
}
#[derive(Serialize)]
pub struct BridgeAcademicPage {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub graduate: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub courses: Option<Vec<BridgeCourseFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub grades: Option<Vec<BridgeGradeFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub statistics: Option<BridgeGradeTotals>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub boya: Option<Vec<BridgeBoyaFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<Vec<BridgeBoyaProgress>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub evaluations: Option<Vec<BridgeEvaluationFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub materials: Option<Vec<BridgeFileEntry>>,
    pub partial: bool,
    pub stale: bool,
}
