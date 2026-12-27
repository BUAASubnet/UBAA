//! CLI JSON 错误载荷与稳定名称映射。

use std::fmt;

use serde::Serialize;
use ubaa_core::facade::SafeError;
use ubaa_core::facade::{ErrorCode, ErrorKind, UbaaError};

/// 安全的 CLI 错误载荷。
#[derive(Clone, Eq, PartialEq, Serialize, schemars::JsonSchema)]
#[serde(rename_all = "camelCase")]
pub struct CliJsonError {
    code: ErrorCode,
    kind: ErrorKind,
    pub(crate) message: String,
    retryable: bool,
}

impl CliJsonError {
    /// 将 Core 错误转换为稳定的宿主载荷。
    #[must_use]
    pub fn from_core(error: UbaaError) -> Self {
        Self {
            code: error.code,
            kind: error.kind,
            message: error.message,
            retryable: error.retryable,
        }
    }
}

impl From<SafeError> for CliJsonError {
    fn from(error: SafeError) -> Self {
        Self {
            code: error.code,
            kind: error.kind,
            message: error.message,
            retryable: error.retryable,
        }
    }
}

impl From<UbaaError> for CliJsonError {
    fn from(error: UbaaError) -> Self {
        Self::from_core(error)
    }
}

impl fmt::Debug for CliJsonError {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("CliJsonError")
            .field("code", &self.code)
            .field("kind", &self.kind)
            .field("message", &"[REDACTED]")
            .field("retryable", &self.retryable)
            .finish()
    }
}
pub(super) fn output_invariant_error(message: &'static str) -> UbaaError {
    UbaaError::new(
        ErrorCode::InternalError,
        ErrorKind::Internal,
        false,
        message,
    )
}
