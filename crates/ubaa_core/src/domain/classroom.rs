use serde::{Deserialize, Serialize};

/// 空闲教室查询响应。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ClassroomQuery {
    pub code: i32,
    pub message: String,
    pub floors: std::collections::BTreeMap<String, Vec<ClassroomInfo>>,
}
/// 一间可用教室。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ClassroomInfo {
    pub id: String,
    pub floor_id: String,
    pub name: String,
    pub available_sections: String,
}

/// 指定日期所在周的教室课程与占用情况。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ClassroomDetail {
    pub code: i32,
    pub message: String,
    pub campus_name: String,
    pub building_name: String,
    pub room_name: String,
    pub capacity: Option<i32>,
    pub week_label: String,
    pub anchor_date: String,
    pub weekdays: Vec<String>,
    pub sessions: Vec<ClassroomCourseSession>,
}

/// 一次连续的教室占用，星期和节次均从 1 开始。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ClassroomCourseSession {
    pub weekday: i32,
    pub start_section: i32,
    pub section_count: i32,
    pub name: String,
}
