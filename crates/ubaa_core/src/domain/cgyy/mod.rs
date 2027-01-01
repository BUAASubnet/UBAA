use std::fmt;

use serde::{Deserialize, Serialize};

use super::ActionEligibility;

#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyVenueSite {
    pub id: i32,
    pub site_name: String,
    pub venue_name: String,
    pub campus_name: String,
    pub seat_count: Option<i32>,
    pub reservation_space_count: Option<i32>,
    pub site_telephone: Option<String>,
    pub open_start_date: Option<String>,
    pub open_end_date: Option<String>,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyPurposeType {
    pub key: i32,
    pub name: String,
}

/// 研讨室用途来源，用于把上游读取和冻结静态回退区分开。
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CgyyPurposeSource {
    /// 成功解析上游用途接口。
    Upstream,
    /// 上游请求或响应不可用时使用冻结定义。
    #[default]
    StaticFallback,
}

/// 研讨室用途及其安全来源诊断。
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyPurposeTypes {
    pub items: Vec<CgyyPurposeType>,
    pub source: CgyyPurposeSource,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyTimeSlot {
    pub id: i32,
    pub begin_time: String,
    pub end_time: String,
    pub label: String,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyySlotStatus {
    pub time_id: i32,
    /// 上游 canonical 预约状态；缺失、越界或类型畸形时保持为空。
    pub reservation_status: Option<i32>,
    /// 当前槽位的 typed 预约资格；`Unknown` 必须按拒绝处理。
    pub reservation_eligibility: ActionEligibility,
    /// 仅在资格明确允许且全部身份字段完整唯一时提供。
    pub reservation_target: Option<CgyyReservationTarget>,
    pub start_date: Option<String>,
    pub end_date: Option<String>,
    pub trade_no: Option<String>,
    pub order_id: Option<i32>,
    pub use_num: Option<i32>,
    pub already_num: Option<i32>,
    pub take_up: Option<bool>,
    pub take_up_explain: Option<String>,
    /// 管理员占用时场馆展示的说明（如杭州“教学使用”）；仅 `adminTake=true` 时提供。
    #[serde(default)]
    pub admin_remark: Option<String>,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyySpaceAvailability {
    pub space_id: i32,
    pub space_name: String,
    pub venue_site_id: i32,
    pub venue_space_group_id: Option<i32>,
    pub slots: Vec<CgyySlotStatus>,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyDayInfo {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub available_dates: Vec<String>,
    pub time_slots: Vec<CgyyTimeSlot>,
    pub spaces: Vec<CgyySpaceAvailability>,
    pub reservation_total_num: Option<i32>,
}
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyOrder {
    pub id: i32,
    pub trade_no: Option<String>,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub reservation_date_detail: Option<String>,
    pub venue_space_name: Option<String>,
    pub campus_name: Option<String>,
    pub venue_name: Option<String>,
    pub site_name: Option<String>,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
    pub phone: Option<String>,
    pub order_status: Option<i32>,
    pub pay_status: Option<i32>,
    pub check_status: Option<i32>,
    pub theme: Option<String>,
    pub purpose_type: Option<i32>,
    pub purpose_type_name: Option<String>,
    pub joiner_num: Option<i32>,
    pub activity_content: Option<String>,
    pub joiners: Option<String>,
    pub check_content: Option<String>,
    pub handle_reason: Option<String>,
    pub remark: Option<String>,
    /// 当前订单的 typed 取消资格；`Unknown` 必须按拒绝处理。
    #[serde(default)]
    pub cancel_eligibility: ActionEligibility,
    /// 仅在身份、状态和取消时限均明确允许时提供。
    #[serde(default)]
    pub cancel_target: Option<CgyyCancelOrderTarget>,
    /// 仅当兼容详情中的 strict 身份与已取消状态足以形成读回证明时提供。
    #[serde(default)]
    pub cancelled_target: Option<CgyyCancelOrderTarget>,
}

/// 北京研讨室的订单与审批结果。成立只说明状态，还须单独核对订单身份和实际时段。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CgyyOrderState {
    Established,
    Pending,
    Rejected,
    Cancelled,
    Unknown,
}

impl CgyyOrderState {
    /// 已取消的订单保留原审批值时，以取消为准。只有正常订单且明确通过审批才算成立。
    #[must_use]
    pub const fn from_statuses(order_status: Option<i32>, check_status: Option<i32>) -> Self {
        match (order_status, check_status) {
            (Some(2), _) => Self::Cancelled,
            (_, Some(status)) if status < 0 => Self::Rejected,
            (_, Some(2..=6)) => Self::Pending,
            (Some(1), Some(1)) => Self::Established,
            _ => Self::Unknown,
        }
    }
}

impl CgyyOrder {
    /// 按北京研讨室规则判断订单状态，独立于取消资格和日程占用。
    #[must_use]
    pub const fn state(&self) -> CgyyOrderState {
        CgyyOrderState::from_statuses(self.order_status, self.check_status)
    }
}

/// 研讨室订单列表分页。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyOrdersPage {
    #[serde(skip)]
    pub complete: bool,
    pub content: Vec<CgyyOrder>,
    pub total_elements: i32,
    pub total_pages: i32,
    pub size: i32,
    pub number: i32,
}

impl CgyyOrdersPage {
    /// 杭州全量订单已合并为一页，保留原请求页大小。
    #[must_use]
    pub fn hangzhou(content: Vec<CgyyOrder>, size: i32, complete: bool) -> Self {
        let total_elements = i32::try_from(content.len()).unwrap_or(i32::MAX);
        Self {
            complete,
            content,
            total_elements,
            total_pages: i32::from(total_elements > 0),
            size,
            number: 0,
        }
    }
}

/// 研讨室预约提交结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationResult {
    pub success: bool,
    pub message: String,
    pub receipt: Option<CgyyReservationReceipt>,
}

/// 研讨室门锁码的安全摘要。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyLockCode {
    /// 上游是否返回了可用的锁码数据；具体锁码永不离开 Core。
    pub available: bool,
}

/// 研讨室预约提交时选择的空间及时段。
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationSelection {
    pub space_id: i32,
    pub time_id: i32,
    pub venue_space_group_id: Option<i32>,
}

/// 研讨室预约槽位的稳定写目标。
///
/// `time_ordinal` 是该时段在上游完整 `spaceTimeInfo` 列表中的零基位置，
/// 只用于本地 fresh authority 与相邻性判断，不进入最终上游表单。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationTarget {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub space_id: i32,
    pub time_id: i32,
    pub venue_space_group_id: Option<i32>,
    pub time_ordinal: i32,
}

/// 研讨室预约 prepare 阶段的安全权威摘要。
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationPreflight {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub targets: Vec<CgyyReservationTarget>,
}

/// 研讨室预约成功后的安全收据。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationReceipt {
    pub order_id: i32,
    pub venue_site_id: Option<i32>,
    pub reservation_date: Option<String>,
    pub order_status: Option<i32>,
}

/// 研讨室订单取消请求；订单标识必须为 canonical 正整数。
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyCancelOrderRequest {
    pub order_id: i32,
}

/// 由 Core 从具有明确订单编号的研讨室订单派生的取消目标。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyCancelOrderTarget {
    pub order_id: i32,
}

/// 研讨室订单取消前的安全权威摘要。
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyCancelOrderPreflight {
    pub target: CgyyCancelOrderTarget,
    pub order_status: i32,
    pub check_status: i32,
    pub reservation_start_date: Option<String>,
    pub reservation_end_date: Option<String>,
}

/// 研讨室订单取消的固定安全结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyCancelOrderResult {
    pub success: bool,
    pub message: String,
}

/// 研讨室预约提交请求。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CgyyReservationSubmitRequest {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub selections: Vec<CgyyReservationSelection>,
    pub phone: String,
    pub theme: String,
    pub purpose_type: i32,
    pub joiner_num: i32,
    pub activity_content: String,
    pub joiners: String,
    pub is_philosophy_social_sciences: bool,
    pub is_off_school_joiner: bool,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_verification: String,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_point_json: String,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_token: String,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_secret_key: Option<String>,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_original_image_base64: Option<String>,
    #[serde(default, skip_serializing)]
    pub(crate) captcha_jigsaw_image_base64: Option<String>,
}

impl CgyyReservationSubmitRequest {
    /// 一次北京研讨室预约允许选择的最大时段数。
    pub const MAX_SELECTIONS: usize = 2;
}

impl fmt::Debug for CgyyReservationSubmitRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("CgyyReservationSubmitRequest")
            .field("venue_site_id", &self.venue_site_id)
            .field("reservation_date", &self.reservation_date)
            .field("selections", &self.selections)
            .field("phone", &"<redacted>")
            .field("theme", &"<redacted>")
            .field("purpose_type", &self.purpose_type)
            .field("joiner_num", &self.joiner_num)
            .field("activity_content", &"<redacted>")
            .field("joiners", &"<redacted>")
            .field(
                "is_philosophy_social_sciences",
                &self.is_philosophy_social_sciences,
            )
            .field("is_off_school_joiner", &self.is_off_school_joiner)
            .field("captcha_verification", &"<redacted>")
            .field("captcha_point_json", &"<redacted>")
            .field("captcha_token", &"<redacted>")
            .field("captcha_secret_key", &"<redacted>")
            .field("captcha_original_image_base64", &"<redacted>")
            .field("captcha_jigsaw_image_base64", &"<redacted>")
            .finish()
    }
}

mod hangzhou;
pub use hangzhou::*;
mod sensitive;
pub use sensitive::CgyyLockDisplay;
