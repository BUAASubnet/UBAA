use crate::error::{Result, UbaaError};
use std::{fmt, io::Read, path::Path};

use serde::{Deserialize, Serialize};

use super::ActionEligibility;

/// 阳光打卡提交的稳定目标。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkSubmitTarget {
    pub classify_id: i32,
    pub item_id: i32,
}

/// 阳光打卡项目。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkItem {
    pub item_id: i32,
    pub name: String,
    pub kind: Option<i32>,
    pub sort: Option<i32>,
    pub submit_eligibility: ActionEligibility,
    pub submit_target: Option<YgdkSubmitTarget>,
}
/// 阳光打卡学期统计。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkTermSummary {
    pub term_id: Option<i32>,
    pub term_name: Option<String>,
    pub term_count: i32,
    /// 在线统计无可用次数时供 Bridge 区分未知和零；持久缓存另有完整度。
    #[serde(skip)]
    pub term_count_unobserved: bool,
    pub term_target: Option<i32>,
    pub week_count: Option<i32>,
    pub week_target: Option<i32>,
    pub month_count: Option<i32>,
    pub month_target: Option<i32>,
    pub day_count: Option<i32>,
    pub good_count: Option<i32>,
}
/// 阳光打卡概览。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkOverview {
    #[serde(skip)]
    pub complete: bool,
    #[serde(skip)]
    pub retained_counts: bool,
    pub summary: YgdkTermSummary,
    pub classify_id: i32,
    pub classify_name: String,
    pub default_item_id: i32,
    pub default_item_name: String,
    pub items: Vec<YgdkItem>,
}
/// 阳光打卡记录。
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkRecord {
    pub record_id: i32,
    pub item_id: Option<i32>,
    pub item_name: Option<String>,
    pub start_time: Option<String>,
    pub end_time: Option<String>,
    pub place: Option<String>,
    pub images: Vec<String>,
    pub is_open: bool,
    pub state: Option<i32>,
    pub created_at: Option<String>,
    pub created_at_label: Option<String>,
}
/// 阳光打卡记录分页。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkRecordsPage<Record = YgdkRecord> {
    pub content: Vec<Record>,
    pub total: i32,
    pub page: i32,
    pub size: i32,
    pub has_more: bool,
}
/// 阳光打卡图片上传。图片字节只在一次请求内存中存在，不写入会话或输出。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkPhotoUpload {
    #[serde(skip_serializing)]
    pub bytes: Vec<u8>,
    #[serde(skip_serializing)]
    pub file_name: String,
    #[serde(skip_serializing)]
    pub mime_type: String,
}
impl YgdkPhotoUpload {
    /// 单张打卡照片的最大字节数。
    pub const MAX_BYTES: usize = 10 * 1024 * 1024;

    /// # Errors
    /// 文件无法读取、大小超限或名称与扩展名无效时返回输入错误。
    pub fn from_path(path: &Path) -> Result<Self> {
        let file =
            std::fs::File::open(path).map_err(|_| UbaaError::invalid_input("无法读取打卡照片"))?;
        let metadata = file
            .metadata()
            .map_err(|_| UbaaError::invalid_input("无法读取打卡照片"))?;
        if !metadata.is_file() {
            return Err(UbaaError::invalid_input("打卡照片必须是普通文件"));
        }
        if !(1..=MAX_YGDK_PHOTO_BYTES).contains(&metadata.len()) {
            return Err(UbaaError::invalid_input(
                "打卡照片大小必须在 1 字节到 10 MiB 之间",
            ));
        }

        let file_name = path
            .file_name()
            .and_then(|value| value.to_str())
            .ok_or_else(|| UbaaError::invalid_input("打卡照片文件名无效"))?;
        if !Self::is_valid_file_name(file_name) {
            return Err(UbaaError::invalid_input("打卡照片文件名无效"));
        }
        let extension = path
            .extension()
            .and_then(|value| value.to_str())
            .ok_or_else(|| UbaaError::invalid_input("打卡照片扩展名无效"))?;
        let subtype = extension.to_ascii_lowercase();
        let subtype = if subtype == "jpg" { "jpeg" } else { &subtype };
        let mime_type = format!("image/{subtype}");
        if !YgdkPhotoUpload::is_valid_mime_type(&mime_type) {
            return Err(UbaaError::invalid_input("打卡照片扩展名无效"));
        }

        let bytes = read_ygdk_photo_bytes(file)?;
        Ok(Self {
            bytes,
            file_name: file_name.to_owned(),
            mime_type,
        })
    }

    /// 判断原始文件名是否符合打卡照片输入合同。
    #[must_use]
    pub fn is_valid_file_name(value: &str) -> bool {
        value == value.trim()
            && (1..=128).contains(&value.chars().count())
            && !matches!(value, "." | "..")
            && !value
                .chars()
                .any(|ch| ch.is_control() || matches!(ch, '/' | '\\' | '"'))
    }

    /// 判断原始 MIME 值是否为打卡照片可用的 image 类型。
    #[must_use]
    pub fn is_valid_mime_type(value: &str) -> bool {
        value.strip_prefix("image/").is_some_and(|subtype| {
            !subtype.is_empty() && subtype.bytes().all(is_http_token_character)
        })
    }

    pub(crate) fn normalized_mime_type(&self) -> Option<&str> {
        Self::is_valid_mime_type(&self.mime_type).then_some(self.mime_type.as_str())
    }
}

fn is_http_token_character(value: u8) -> bool {
    value.is_ascii_alphanumeric()
        || matches!(
            value,
            b'!' | b'#'
                | b'$'
                | b'%'
                | b'&'
                | b'\''
                | b'*'
                | b'+'
                | b'-'
                | b'.'
                | b'^'
                | b'_'
                | b'`'
                | b'|'
                | b'~'
        )
}
impl fmt::Debug for YgdkPhotoUpload {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("YgdkPhotoUpload")
            .field("bytes", &format_args!("[{} bytes]", self.bytes.len()))
            .field("file_name", &"[REDACTED]")
            .field(
                "mime_type",
                &self.normalized_mime_type().unwrap_or("[INVALID]"),
            )
            .finish()
    }
}
/// 阳光打卡提交请求。
#[derive(Clone, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkClockinSubmitRequest {
    pub target: YgdkSubmitTarget,
    pub start_time: String,
    pub end_time: String,
    pub place: Option<String>,
    pub share_to_square: bool,
    pub photo: YgdkPhotoUpload,
}
impl fmt::Debug for YgdkClockinSubmitRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("YgdkClockinSubmitRequest")
            .field("target", &self.target)
            .field("start_time", &"[已隐藏]")
            .field("end_time", &"[已隐藏]")
            .field("place", &self.place.as_ref().map(|_| "[已隐藏]"))
            .field("share_to_square", &self.share_to_square)
            .field("photo", &self.photo)
            .finish()
    }
}
/// 阳光打卡提交前由 Core fresh 复核形成的规范化结果。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct YgdkSubmitPreflight {
    pub request: YgdkClockinSubmitRequest,
    pub item_name: String,
}
/// 阳光打卡提交结果。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Default, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct YgdkClockinSubmitResult {
    pub success: bool,
    pub message: String,
    pub record_id: Option<i32>,
}

const MAX_YGDK_PHOTO_BYTES: u64 = YgdkPhotoUpload::MAX_BYTES as u64;

fn read_ygdk_photo_bytes(reader: impl Read) -> Result<Vec<u8>> {
    let mut reader = reader.take(MAX_YGDK_PHOTO_BYTES + 1);
    let mut bytes = Vec::new();
    reader
        .read_to_end(&mut bytes)
        .map_err(|_| UbaaError::invalid_input("无法读取打卡照片"))?;
    if bytes.is_empty() || bytes.len() as u64 > MAX_YGDK_PHOTO_BYTES {
        return Err(UbaaError::invalid_input(
            "打卡照片大小必须在 1 字节到 10 MiB 之间",
        ));
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::error::ErrorCode;
    #[derive(Default)]
    struct CountingReader {
        bytes_read: u64,
    }

    impl Read for CountingReader {
        fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
            buffer.fill(1);
            self.bytes_read += buffer.len() as u64;
            Ok(buffer.len())
        }
    }

    #[test]
    fn 阳光打卡照片读取恰好限制到十_mib_加一字节() {
        let mut reader = CountingReader::default();

        let error = read_ygdk_photo_bytes(&mut reader).expect_err("超限照片必须失败关闭");

        assert_eq!(error.code, ErrorCode::InvalidInput);
        assert_eq!(error.message, "打卡照片大小必须在 1 字节到 10 MiB 之间");
        assert_eq!(reader.bytes_read, MAX_YGDK_PHOTO_BYTES + 1);
    }
}
