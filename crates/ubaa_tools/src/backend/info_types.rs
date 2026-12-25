use serde::{Deserialize, Serialize};
#[derive(schemars::JsonSchema, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CampusInfoScope {
    Profile,
    CampusCard,
    Network,
    UnreadMailCount,
    ExerciseProgress,
    #[serde(skip)]
    ExerciseRecords,
    CampusGuide,
    AppStatus,
    Finance,
    Fitness,
    Dormitory,
}
#[derive(schemars::JsonSchema, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct CampusInfoRequest {
    #[serde(skip)]
    pub pagination: Option<(i32, i32)>,
    pub query: Option<String>,
    pub scope: CampusInfoScope,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub term: Option<String>,
}
#[derive(Serialize)]
pub struct Department {
    pub department: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus: Option<String>,
}
#[derive(Serialize)]
pub struct MetricAmount {
    pub value: String,
    pub unit: String,
}
#[derive(Serialize)]
pub struct NetworkFact {
    pub product: String,
    pub used: MetricAmount,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub remaining: Option<MetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub billable_remaining: Option<MetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub balance: Option<MetricAmount>,
}
#[derive(Serialize)]
pub struct ExerciseProgress {
    pub period: String,
    pub completed_count: i32,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub target_count: Option<i32>,
}
#[derive(Serialize)]
pub struct GuideTopic {
    pub topic: String,
    pub summary: String,
}
#[derive(Serialize)]
pub struct AppStatus {
    pub route: String,
    pub online: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub campus_network: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub local_sessions: Option<Vec<String>>,
    pub campus: String,
}
#[derive(Serialize)]
pub struct IncomeFact {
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
pub struct FitnessFact {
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
pub struct ElectricityMeterFact {
    pub kind: ubaa_core::facade::MeterKind,
    pub remaining_kwh: f64,
    pub unit_price_yuan: String,
    pub reference_amount_yuan: String,
    pub reading_time: String,
}
#[derive(Serialize)]
pub struct DormitoryFact {
    pub campus: String,
    pub area: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub bed: String,
    pub meters: Vec<ElectricityMeterFact>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub meter_notice: Option<String>,
}
#[derive(Serialize, Default)]
pub struct FitnessMetrics {
    pub year: u16,
    pub available_years: Vec<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height_cm: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub weight_kg: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lung_ml: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reach_cm: Option<f64>,
}
#[derive(Serialize, Default)]
pub struct CampusInfoPage {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exercise_records: Option<ubaa_core::facade::YgdkRecordsPage>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fitness_metrics: Option<FitnessMetrics>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub profile: Option<Department>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus_card: Option<MetricAmount>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub network: Option<Vec<NetworkFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub unread_count: Option<i32>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub exercise_progress: Option<Vec<ExerciseProgress>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exercise_items: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub campus_guide: Option<Vec<GuideTopic>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub app_status: Option<AppStatus>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub finance: Option<Vec<IncomeFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fitness: Option<Vec<FitnessFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dormitory: Option<DormitoryFact>,
    pub partial: bool,
    pub stale: bool,
}
