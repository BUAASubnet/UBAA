use serde::{Deserialize, Serialize};

use super::ActionEligibility;

/// 一条 iClass 课堂签到状态。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninClass {
    /// 上游课程安排标识。
    pub course_id: String,
    /// 课程显示名称。
    pub course_name: String,
    /// 上课开始时间。
    pub class_begin_time: String,
    /// 上课结束时间。
    pub class_end_time: String,
    /// 上游原始签到状态；缺失或畸形时为 `None`，不得推断为未签到。
    pub sign_status: Option<i32>,
    /// Core 根据今日响应判定的签到资格；`Unknown` 必须按拒绝处理。
    pub signin_eligibility: ActionEligibility,
    /// Core 已核对的课程安排目标；空标识不会成为写目标。
    pub signin_target: Option<String>,
}

/// iClass 可查询考勤的学期。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninTerm {
    pub code: String,
    pub name: String,
    pub begin_date: String,
    pub end_date: String,
    pub is_current: bool,
}

/// 学期内的选课信息。课程编号用于查询该课程的全部考勤记录。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninCourse {
    pub course_id: String,
    pub course_name: String,
    pub teacher_name: String,
    pub begin_date: String,
    pub end_date: String,
}

/// 可选学期及所选学期的课程。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninAttendanceCourses {
    pub terms: Vec<SigninTerm>,
    pub selected_term_code: String,
    pub courses: Vec<SigninCourse>,
}

/// 一次排课的学生考勤记录。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninAttendanceRecord {
    pub course_sched_id: String,
    pub teach_time: String,
    pub class_begin_time: String,
    pub class_end_time: String,
    /// 1 表示出勤，0 表示缺勤，其余值和缺失状态计入未知。
    pub sign_status: Option<i32>,
}

/// 按上课时间倒序排列的课程考勤明细与统计。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninCourseAttendance {
    pub course_id: String,
    pub records: Vec<SigninAttendanceRecord>,
    pub total_count: u32,
    pub attended_count: u32,
    pub absent_count: u32,
    pub unknown_count: u32,
}

/// 供扫码客户端使用的课堂签到二维码内容。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SigninQr {
    /// 由扫码客户端打开的签到地址。
    pub content: String,
    /// 应用偏移后的毫秒时间戳。
    pub timestamp: i64,
}

/// 扫码结果中的课程安排与毫秒时间戳。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ScannedSigninQr {
    /// 供宿主与当前课程比对的排课标识。
    pub course_id: String,
    /// 二维码中的十进制毫秒时间戳。
    pub timestamp: String,
}

/// 课堂签到写操作结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SigninActionResult {
    pub code: i32,
    pub success: bool,
    pub message: String,
}
