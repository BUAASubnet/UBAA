//! 宿舍位置与电表读数的最小只读投影。

use std::fmt;

use serde::{Deserialize, Serialize};

/// 本人宿舍位置信息，不包含姓名、学号、手机号或证件号。
#[derive(Clone, Deserialize, Eq, PartialEq, Serialize)]
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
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

impl fmt::Debug for DormitoryInfo {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter.write_str("DormitoryInfo([已隐藏])")
    }
}

/// 宿舍房间电表类型。
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "snake_case")]
pub enum MeterKind {
    AirConditioning,
    Lighting,
}

/// 单个匹配电表的剩余电量、电价与估算参考金额。
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub struct ElectricityMeter {
    pub id: i64,
    pub meter_no: String,
    pub kind: MeterKind,
    pub address: String,
    pub remaining_kwh: f64,
    /// 每度电价，以万分之一元为单位，与参考金额计算使用同一精度。
    pub unit_price_ten_thousandths: u32,
    pub reference_amount_cents: i64,
    pub reading_time: String,
}

/// 宿舍房间的空调、照明电表读数及故障提示。
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub struct ElectricityMeters {
    pub meters: Vec<ElectricityMeter>,
    pub meter_notice: Option<String>,
}

/// 宿舍位置及唯一匹配到的空调、照明电表快照。
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[serde(rename_all = "camelCase")]
pub struct DormitorySnapshot {
    pub dormitory: DormitoryInfo,
    pub meters: Vec<ElectricityMeter>,
    pub meter_notice: Option<String>,
}
