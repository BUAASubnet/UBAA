use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DormitoryInfo {
    pub campus: String,
    pub area: String,
    pub building: String,
    pub floor: String,
    pub room: String,
    pub bed: String,
    pub bed_code: String,
}

#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum MeterKind {
    AirConditioning,
    Lighting,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ElectricityMeter {
    pub id: u64,
    pub meter_no: String,
    pub kind: MeterKind,
    pub address: String,
    pub remaining_kwh: f64,
    pub unit_price_cents: u32,
    pub reference_amount_cents: u64,
    pub reading_time: String,
}

#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DormitorySnapshot {
    pub dormitory: DormitoryInfo,
    pub meters: Vec<ElectricityMeter>,
    pub meter_notice: Option<String>,
}
