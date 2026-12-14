use serde::{Deserialize, Serialize};
#[derive(Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum BridgeCampusInfoScope {
    Profile,
    CampusCard,
    Network,
    UnreadMailCount,
    ExerciseProgress,
    CampusGuide,
    AppStatus,
    Finance,
    Fitness,
}
#[derive(Serialize, Deserialize)]
pub struct BridgeCampusInfoRequest {
    pub query: Option<String>,
    pub scope: BridgeCampusInfoScope,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
}
#[derive(Serialize)]
pub struct BridgeDepartment {
    pub department: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus: Option<String>,
}
#[derive(Serialize)]
pub struct BridgeMetricAmount {
    pub value: String,
    pub unit: String,
}
#[derive(Serialize)]
pub struct BridgeNetworkFact {
    pub product: String,
    pub used: BridgeMetricAmount,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remaining: Option<BridgeMetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub billable_remaining: Option<BridgeMetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub balance: Option<BridgeMetricAmount>,
}
#[derive(Serialize)]
pub struct BridgeExerciseProgress {
    pub period: String,
    pub completed_count: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_count: Option<i32>,
}
#[derive(Serialize)]
pub struct BridgeGuideTopic {
    pub topic: String,
    pub summary: String,
}
#[derive(Serialize)]
pub struct BridgeAppStatus {
    pub route: String,
    pub online: bool,
    pub campus: String,
}
#[derive(Serialize)]
pub struct BridgeIncomeFact {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub date: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub category: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub amount: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub paid: Option<f64>,
}
#[derive(Serialize)]
pub struct BridgeFitnessFact {
    pub term: String,
    pub item: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub score: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub level: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub result: Option<String>,
}
#[derive(Serialize)]
pub struct BridgeCampusInfoPage {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub profile: Option<BridgeDepartment>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus_card: Option<BridgeMetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub network: Option<Vec<BridgeNetworkFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unread_count: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exercise_progress: Option<Vec<BridgeExerciseProgress>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus_guide: Option<Vec<BridgeGuideTopic>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_status: Option<BridgeAppStatus>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub finance: Option<Vec<BridgeIncomeFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fitness: Option<Vec<BridgeFitnessFact>>,
    pub partial: bool,
    pub stale: bool,
}
