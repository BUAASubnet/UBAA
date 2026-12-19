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
    pub action: Option<BridgeAcademicAction>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target: Option<BridgeAcademicTarget>,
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
