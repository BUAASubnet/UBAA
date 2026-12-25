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
    Reimbursements,
    Fitness,
    Dormitory,
    Electricity,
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
    pub year_month: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub project_name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub department: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub amount_yuan: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tax_yuan: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub paid_yuan: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub tax_rate: Option<String>,
}

#[derive(Serialize)]
pub struct IncomeSummary {
    pub count: usize,
    pub gross_total_yuan: Option<String>,
    pub tax_total_yuan: Option<String>,
    pub paid_total_yuan: Option<String>,
    pub missing_amount_count: usize,
    pub missing_tax_count: usize,
    pub missing_paid_count: usize,
}

#[derive(Serialize)]
pub struct ReimbursementFact {
    #[serde(skip_serializing_if = "Option::is_none")]
    pub voucher_date: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub voucher_number: Option<String>,
    pub entry_number: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub amount_yuan: Option<String>,
    pub status: ubaa_core::facade::FinanceReimbursementStatus,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub status_text: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub counterparty: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub counterparty_bank: Option<String>,
}

#[derive(Serialize)]
pub struct ReimbursementSummary {
    pub total_count: usize,
    pub succeeded_count: usize,
    pub failed_count: usize,
    pub unknown_status_count: usize,
    pub missing_amount_count: usize,
    pub succeeded_total_yuan: Option<String>,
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
    pub estimated_fee_yuan: String,
    pub reading_time: String,
}
#[derive(Serialize)]
pub struct ElectricityFact {
    pub meters: Vec<ElectricityMeterFact>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub meter_notice: Option<String>,
}
#[derive(Serialize)]
pub struct DormitoryFact {
    pub campus: String,
    pub area: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub bed: String,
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
    pub finance_summary: Option<IncomeSummary>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reimbursements: Option<Vec<ReimbursementFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub reimbursements_summary: Option<ReimbursementSummary>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub fitness: Option<Vec<FitnessFact>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dormitory: Option<DormitoryFact>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub electricity: Option<ElectricityFact>,
    pub partial: bool,
    pub stale: bool,
}
