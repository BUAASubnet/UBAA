use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::num::NonZeroU32;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Status {
    Ok,
    Declined,
    Denied,
    PendingApproval,
    Unknown,
    Error,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CoverageState {
    Complete,
    Partial,
    Empty,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Coverage {
    pub state: CoverageState,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub missing_sources: Vec<String>,
    #[serde(default)]
    pub stale: bool,
    #[serde(default)]
    pub truncated: bool,
    #[serde(default)]
    pub has_more: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub next_page: Option<NonZeroU32>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ErrorCode {
    InvalidArgs,
    StaleRef,
    Ineligible,
    AuthRequired,
    Unsupported,
    Unavailable,
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ToolError {
    pub code: ErrorCode,
    pub message: String,
}

impl ToolError {
    #[must_use]
    pub fn new(code: ErrorCode, message: &str) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }

    #[must_use]
    pub fn unavailable() -> Self {
        Self::new(ErrorCode::Unavailable, "本次操作不可用")
    }
    #[must_use]
    pub fn stale() -> Self {
        Self::new(ErrorCode::StaleRef, "引用已失效，请重新查询")
    }
}

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct ToolOutput {
    pub status: Status,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub coverage: Option<Coverage>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub data: Option<Value>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<ToolError>,
}

impl ToolOutput {
    #[must_use]
    pub fn new(status: Status) -> Self {
        Self {
            status,
            coverage: None,
            data: None,
            error: None,
        }
    }
    #[must_use]
    pub fn ok(data: Value) -> Self {
        Self {
            data: Some(data),
            ..Self::new(Status::Ok)
        }
    }
}

impl From<ToolError> for ToolOutput {
    fn from(error: ToolError) -> Self {
        Self {
            error: Some(error),
            ..Self::new(Status::Error)
        }
    }
}
