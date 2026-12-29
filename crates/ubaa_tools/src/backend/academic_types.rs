use super::file_types::FileEntry;
use serde::{Deserialize, Serialize};
#[derive(schemars::JsonSchema, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum AcademicScope {
    Courses,
    Grades,
    Credits,
    BoyaAvailable,
    BoyaEnrolled,
    BoyaProgress,
    Evaluations,
    CourseMaterials,
    Attendance,
}
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, Default)]
pub struct AcademicTarget {
    pub key: String,
    pub route: String,
    pub title: String,
    pub course_id: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub record_id: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selection: Option<String>,
}
#[derive(schemars::JsonSchema, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct AcademicRequest {
    pub scope: AcademicScope,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub all_terms: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fit_free: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub folder: Option<FileEntry>,
}
#[derive(Serialize)]
pub struct CourseFact {
    #[serde(skip)]
    pub key: Option<String>,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub teacher: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub credits: Option<f64>,
}
#[derive(Serialize, Deserialize)]
pub struct GradeFact {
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
#[derive(Serialize, Default)]
pub struct GradeTotals {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub term_name: Option<String>,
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
#[derive(Serialize, Default)]
pub struct BoyaFact {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub selectable: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub already_selected: Option<bool>,
    pub target: AcademicTarget,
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checkin_status: Option<String>,
}
#[derive(Serialize)]
pub struct BoyaProgress {
    pub category: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub completed: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub required: Option<i32>,
}
#[derive(Serialize)]
pub struct EvaluationFact {
    pub target: AcademicTarget,
    pub course: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub teacher: Option<String>,
    pub evaluated: bool,
    #[serde(default)]
    pub eligible: bool,
}
#[derive(Serialize, Default)]
pub struct AttendanceTermFact {
    pub code: String,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub begin_date: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end_date: Option<String>,
    pub current: bool,
}
#[derive(Serialize, Default)]
pub struct AttendanceCourseFact {
    #[serde(skip)]
    pub course_id: String,
    pub name: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub teacher: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term_code: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub begin_date: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub end_date: Option<String>,
}
#[derive(Serialize, Default)]
pub struct AcademicPage {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub graduate: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub courses: Option<Vec<CourseFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub grades: Option<Vec<GradeFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub statistics: Option<GradeTotals>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub term_summaries: Option<Vec<GradeTotals>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub boya: Option<Vec<BoyaFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub progress: Option<Vec<BoyaProgress>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub evaluations: Option<Vec<EvaluationFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attendance: Option<Vec<AttendanceCourseFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attendance_term: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub attendance_terms: Option<Vec<AttendanceTermFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub materials: Option<Vec<FileEntry>>,
    pub partial: bool,
    pub stale: bool,
}
