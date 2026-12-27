//! 随手拍（校园报修、咨询诉求与评价）的安全公开投影。

use std::fmt;

use chrono::{Months, NaiveDate};
use serde::{Deserialize, Serialize};

use crate::error::{Result, UbaaError};

/// 随手拍业务类型。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum RepairKind {
    /// 报修服务申请。
    #[default]
    Repair,
    /// 咨询及诉求。
    Request,
}

impl RepairKind {
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Repair => "repair",
            Self::Request => "request",
        }
    }
}

/// 列表查询范围。
///
/// 报修使用 `yyyy-MM`，咨询及诉求使用 `yyyy-MM-dd` 且跨度不得超过 12 个月。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairListQuery {
    pub kind: RepairKind,
    pub start: String,
    pub end: String,
}

impl RepairListQuery {
    /// 校验日期格式、先后关系与诉求最大跨度。
    ///
    /// # Errors
    /// 格式、日期或跨度无效时返回输入错误。
    pub fn validate(&self) -> Result<()> {
        match self.kind {
            RepairKind::Repair => {
                let start = parse_month(&self.start)?;
                let end = parse_month(&self.end)?;
                if end < start {
                    return Err(UbaaError::invalid_input("结束月份不能早于开始月份"));
                }
            }
            RepairKind::Request => {
                let start = parse_date(&self.start)?;
                let end = parse_date(&self.end)?;
                if end < start {
                    return Err(UbaaError::invalid_input("结束日期不能早于开始日期"));
                }
                let limit = start
                    .checked_add_months(Months::new(12))
                    .ok_or_else(|| UbaaError::invalid_input("日期范围超出有效范围"))?;
                if end > limit {
                    return Err(UbaaError::invalid_input(
                        "咨询及诉求查询范围不能超过 12 个月",
                    ));
                }
            }
        }
        Ok(())
    }
}

/// 列表或详情中的标签与值。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairField {
    pub label: String,
    pub value: String,
}

impl fmt::Debug for RepairField {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairField")
            .field("label", &self.label)
            .field("value", &"[REDACTED]")
            .finish()
    }
}

/// 列表或详情中的照片引用。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairPhoto {
    pub file_id: String,
    pub file_name: String,
}

impl fmt::Debug for RepairPhoto {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairPhoto")
            .field("file_id", &"[REDACTED]")
            .field("file_name", &"[REDACTED]")
            .finish()
    }
}

/// 由列表 `GoComment` 跳转评价页所需的目标。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairReviewTarget {
    pub kind: RepairKind,
    pub bill_no: String,
    pub client_code: String,
}

impl fmt::Debug for RepairReviewTarget {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairReviewTarget")
            .field("kind", &self.kind)
            .field("bill_no", &"[REDACTED]")
            .field("client_code", &"[REDACTED]")
            .finish()
    }
}

/// 列表中的一条报修或诉求记录。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairRecord {
    pub kind: RepairKind,
    pub bill_id: String,
    pub bill_no: String,
    pub status: String,
    pub fields: Vec<RepairField>,
    pub photos: Vec<RepairPhoto>,
    pub review_target: Option<RepairReviewTarget>,
    pub review_label: Option<String>,
}

impl fmt::Debug for RepairRecord {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairRecord")
            .field("kind", &self.kind)
            .field("bill_id", &"[REDACTED]")
            .field("bill_no", &"[REDACTED]")
            .field("status", &self.status)
            .field("fields", &self.fields)
            .field("photos", &self.photos)
            .field("review_target", &self.review_target)
            .field("review_label", &"[REDACTED]")
            .finish()
    }
}

/// 列表读取结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairPage {
    pub kind: RepairKind,
    pub items: Vec<RepairRecord>,
}

/// 处理进度中的一条节点。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairProgress {
    pub stage: String,
    pub time: String,
    pub handler: String,
}

impl fmt::Debug for RepairProgress {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairProgress")
            .field("stage", &self.stage)
            .field("time", &self.time)
            .field("handler", &"[REDACTED]")
            .finish()
    }
}

/// 报修详情与进度。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairDetail {
    pub kind: RepairKind,
    pub bill_id: String,
    pub bill_no: String,
    pub fields: Vec<RepairField>,
    pub progress: Vec<RepairProgress>,
    pub photos: Vec<RepairPhoto>,
}

impl fmt::Debug for RepairDetail {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairDetail")
            .field("kind", &self.kind)
            .field("bill_id", &"[REDACTED]")
            .field("bill_no", &"[REDACTED]")
            .field("fields", &self.fields)
            .field("progress", &self.progress)
            .field("photos", &self.photos)
            .finish()
    }
}

/// 图片原始字节；不参与序列化，`Debug` 不输出内容。
#[derive(Clone, Default, Eq, PartialEq)]
pub struct RepairImage {
    pub bytes: Vec<u8>,
    pub content_type: Option<String>,
}

impl fmt::Debug for RepairImage {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairImage")
            .field("bytes", &format_args!("[{} bytes]", self.bytes.len()))
            .field(
                "content_type",
                &self
                    .content_type
                    .as_deref()
                    .map_or("[none]", sanitize_content_type),
            )
            .finish()
    }
}

fn sanitize_content_type(value: &str) -> &str {
    if value.len() <= 64
        && value
            .bytes()
            .all(|byte| byte.is_ascii_alphanumeric() || matches!(byte, b'/' | b'+' | b'-' | b'.'))
    {
        value
    } else {
        "[invalid]"
    }
}

/// 地址级联或诉求类型目录项。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairOption {
    pub id: String,
    pub name: String,
}

/// 新建表单页给出的诉求类别选项。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairChoice {
    pub value: String,
    pub label: String,
}

/// 咨询/诉求新建表单当前可提交选项。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairRequestForm {
    pub request_types: Vec<RepairOption>,
    pub choices: Vec<RepairChoice>,
}

/// 新建报修表单当前可预约日期范围。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairAppointmentForm {
    pub min_date: String,
    pub max_date: String,
}

/// 评价星级。公开合同使用 1 至 5 星，发送前映射为上游隐藏值 `0..=4`。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairScores {
    pub attitude: u32,
    pub efficiency: u32,
    pub quality: u32,
}

impl RepairScores {
    /// 校验三项评分均在 1 至 5 星。
    ///
    /// # Errors
    /// 任一评分越界时返回输入错误。
    pub fn validate(&self) -> Result<()> {
        if [self.attitude, self.efficiency, self.quality]
            .into_iter()
            .all(|score| (1..=5).contains(&score))
        {
            Ok(())
        } else {
            Err(UbaaError::invalid_input("评价评分必须在 1 至 5 星之间"))
        }
    }

    pub(crate) fn to_upstream(self) -> [u32; 3] {
        [self.attitude - 1, self.efficiency - 1, self.quality - 1]
    }
}

/// 评价页当前状态。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum RepairReviewState {
    #[default]
    Editable,
    ReadOnly,
}

/// 评价页当前状态。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairReviewView {
    pub target: RepairReviewTarget,
    pub state: RepairReviewState,
    pub scores: Option<RepairScores>,
    pub content: String,
}

impl fmt::Debug for RepairReviewView {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairReviewView")
            .field("target", &self.target)
            .field("state", &self.state)
            .field("scores", &self.scores)
            .field("content", &"[REDACTED]")
            .finish()
    }
}

/// 新建报修或咨询诉求的用户输入。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairCreateInput {
    pub kind: RepairKind,
    pub campus_id: String,
    pub community_id: String,
    pub building_id: String,
    pub room: String,
    /// 咨询及诉求类型原始 `Number`（报修不使用）。
    pub request_type: Option<String>,
    /// 咨询及诉求页面选项：`1` 投诉、`2` 建议（报修不使用）。
    pub option_value: Option<u32>,
    /// 预约日期 `yyyy-MM-dd`，仅报修可用。
    pub appointment_date: Option<String>,
    /// 预约时间 `HH:mm`，仅报修可用。
    pub appointment_time: Option<String>,
    pub phone: String,
    pub unit: Option<String>,
    pub content: String,
    pub photos: Vec<RepairPhotoUpload>,
}

impl fmt::Debug for RepairCreateInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairCreateInput")
            .field("kind", &self.kind)
            .field("campus_id", &"[REDACTED]")
            .field("community_id", &"[REDACTED]")
            .field("building_id", &"[REDACTED]")
            .field("room", &"[REDACTED]")
            .field("request_type", &self.request_type)
            .field("option_value", &self.option_value)
            .field("appointment_date", &self.appointment_date)
            .field("appointment_time", &"[REDACTED]")
            .field("phone", &"[REDACTED]")
            .field("unit", &self.unit.as_ref().map(|_| "[REDACTED]"))
            .field("content", &"[REDACTED]")
            .field("photos", &self.photos)
            .finish()
    }
}

/// 评价提交输入。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairReviewInput {
    pub target: RepairReviewTarget,
    pub scores: RepairScores,
    pub content: String,
}

impl fmt::Debug for RepairReviewInput {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairReviewInput")
            .field("target", &self.target)
            .field("scores", &self.scores)
            .field("content", &"[REDACTED]")
            .finish()
    }
}

/// 新建成功并唯一回读确认后的结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairCreated {
    pub kind: RepairKind,
    pub record: RepairRecord,
}

/// 新建报修/咨询诉求照片上传。
///
/// 数量、单张与总大小限制属于 UBAA 产品/安全限制，不是学校上游限制。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RepairPhotoUpload {
    #[serde(skip_serializing)]
    pub bytes: Vec<u8>,
    #[serde(skip_serializing)]
    pub file_name: String,
    #[serde(skip_serializing)]
    pub mime_type: String,
}

impl RepairPhotoUpload {
    /// UBAA 产品/安全限制：单次最多 9 张。
    pub const MAX_PHOTOS: usize = 9;
    /// UBAA 产品/安全限制：单张最大 10 MiB。
    pub const MAX_BYTES: usize = 10 * 1024 * 1024;
    /// UBAA 产品/安全限制：单次总计最大 24 MiB。
    pub const MAX_TOTAL_BYTES: usize = 24 * 1024 * 1024;

    /// 校验单张照片及单次总数/总大小。
    ///
    /// # Errors
    /// 任一限制或 MIME/扩展名不匹配时返回输入错误。
    pub(crate) fn validate_all(photos: &[Self]) -> Result<()> {
        if photos.len() > Self::MAX_PHOTOS {
            return Err(UbaaError::invalid_input("照片最多上传 9 张"));
        }
        let mut total = 0usize;
        for photo in photos {
            if !(1..=Self::MAX_BYTES).contains(&photo.bytes.len()) {
                return Err(UbaaError::invalid_input(
                    "照片单张大小必须在 1 字节至 10 MiB 之间",
                ));
            }
            if !Self::is_valid_file_name(&photo.file_name) {
                return Err(UbaaError::invalid_input("照片文件名无效"));
            }
            let extension = std::path::Path::new(&photo.file_name)
                .extension()
                .and_then(|value| value.to_str())
                .and_then(mime_for_extension)
                .ok_or_else(|| UbaaError::invalid_input("照片仅支持 JPEG 或 PNG"))?;
            if photo.normalized_mime_type() != Some(extension) {
                return Err(UbaaError::invalid_input("照片类型与扩展名不匹配"));
            }
            total = total
                .checked_add(photo.bytes.len())
                .ok_or_else(|| UbaaError::invalid_input("照片总大小超出限制"))?;
            if total > Self::MAX_TOTAL_BYTES {
                return Err(UbaaError::invalid_input("照片总计不能超过 24 MiB"));
            }
        }
        Ok(())
    }

    #[must_use]
    pub fn is_valid_file_name(value: &str) -> bool {
        value == value.trim()
            && (1..=128).contains(&value.chars().count())
            && !matches!(value, "." | "..")
            && !value
                .chars()
                .any(|ch| ch.is_control() || matches!(ch, '/' | '\\' | '"'))
    }

    pub(crate) fn normalized_mime_type(&self) -> Option<&'static str> {
        match self.mime_type.trim().to_ascii_lowercase().as_str() {
            "image/jpeg" => Some("image/jpeg"),
            "image/png" => Some("image/png"),
            _ => None,
        }
    }
}

fn mime_for_extension(extension: &str) -> Option<&'static str> {
    let ext = extension.trim().to_ascii_lowercase();
    match ext.as_str() {
        "jpeg" | "jpg" | "png" => mime_guess::from_ext(&ext).first_raw(),
        _ => None,
    }
}

impl fmt::Debug for RepairPhotoUpload {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("RepairPhotoUpload")
            .field("bytes", &format_args!("[{} bytes]", self.bytes.len()))
            .field("file_name", &"[REDACTED]")
            .field(
                "mime_type",
                &self.normalized_mime_type().unwrap_or("[INVALID]"),
            )
            .finish()
    }
}

pub(crate) fn parse_month(value: &str) -> Result<NaiveDate> {
    if value != value.trim() || value.len() != 7 || value.as_bytes().get(4) != Some(&b'-') {
        return Err(UbaaError::invalid_input("报修查询月份必须为 yyyy-MM"));
    }
    let parsed = NaiveDate::parse_from_str(&format!("{value}-01"), "%Y-%m-%d")
        .map_err(|_| UbaaError::invalid_input("报修查询月份必须为 yyyy-MM"))?;
    if parsed.format("%Y-%m").to_string() != value {
        return Err(UbaaError::invalid_input("报修查询月份必须为 yyyy-MM"));
    }
    Ok(parsed)
}

pub(crate) fn parse_date(value: &str) -> Result<NaiveDate> {
    if value != value.trim() || value.len() != 10 {
        return Err(UbaaError::invalid_input("日期必须为 yyyy-MM-dd"));
    }
    let parsed = NaiveDate::parse_from_str(value, "%Y-%m-%d")
        .map_err(|_| UbaaError::invalid_input("日期必须为 yyyy-MM-dd"))?;
    if parsed.format("%Y-%m-%d").to_string() != value {
        return Err(UbaaError::invalid_input("日期必须为 yyyy-MM-dd"));
    }
    Ok(parsed)
}
