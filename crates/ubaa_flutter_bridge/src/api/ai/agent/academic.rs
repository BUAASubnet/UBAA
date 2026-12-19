use serde::Serialize;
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
