//! CLI JSON 错误载荷与稳定名称映射。

use std::fmt;

use serde::Serialize;
use ubaa_core::facade::SafeError;
use ubaa_core::facade::{ErrorCode, ErrorKind, Result, UbaaError};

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

    /// 转换经过校验的聚合错误投影。
    ///
    /// # Errors
    ///
    /// 投影包含未知代码或类别时返回内部错误。
    pub fn try_from_safe(error: SafeError) -> Result<Self> {
        use serde::{Deserialize as _, de::IntoDeserializer as _};
        let invalid = |_: serde::de::value::Error| output_invariant_error("聚合错误代码或类别无效");
        Ok(Self {
            code: ErrorCode::deserialize(error.code.into_deserializer()).map_err(invalid)?,
            kind: ErrorKind::deserialize(error.kind.into_deserializer()).map_err(invalid)?,
            message: error.message,
            retryable: error.retryable,
        })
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
