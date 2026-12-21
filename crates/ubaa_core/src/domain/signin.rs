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
