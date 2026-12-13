//! 模型输入先检查用户原话，再通过 Rig 的传输钩子检查最终消息，覆盖工具回传和独立提取请求。
use crate::AiError;
use rig_agent::completion::PromptError;
use rig_core::{
    ProviderError,
    http_client::{self, Bytes, DynHttpClient, Exchange, HeaderMap, HttpClientExt, HttpMiddleware},
    wasm_compat::WasmBoxedFuture,
};
use serde_json::Value;

#[cfg(test)]
mod tests;

pub(crate) use crate::history::input::raw_field;
pub use crate::history::input::sensitive_input;

pub(crate) fn check(input: &str) -> Result<(), AiError> {
    if sensitive_input(input) {
        Err(AiError::SensitiveInput)
    } else {
        Ok(())
    }
}

pub(crate) fn configuration(address: &str, model: &str, key: &str) -> Result<(), AiError> {
    check(model)?;
    check(address)?;
    if key.len() >= 8 && (address.contains(key) || model.contains(key)) {
        return Err(AiError::SensitiveInput);
    }
    Ok(())
}

struct Protect;

#[derive(Debug)]
struct Blocked;

impl std::fmt::Display for Blocked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("本次消息包含凭据，已停止发送")
    }
}

impl std::error::Error for Blocked {}

pub(crate) fn is_blocked(error: &PromptError) -> bool {
    match error {
        PromptError::Provider(ProviderError::Http(http)) => {
            matches!(http.as_ref(), http_client::Error::Permanent(cause) if cause.is::<Blocked>())
        }
        // 流式调用经 Rig 转成报告后不再保留原始错误类型。只比对本地传输错误，不看响应正文。
        PromptError::Report(report) if report.kind == rig_core::ErrorKind::Http => {
            report.message == ProviderError::from(blocked_error()).to_string()
        }
        _ => false,
    }
}

fn blocked_error() -> http_client::Error {
    http_client::Error::Permanent(Box::new(Blocked))
}

pub(crate) fn guard(http: impl HttpClientExt + 'static) -> DynHttpClient {
    DynHttpClient::new(http).with_middleware(Protect)
}

fn blocked(value: &Value, key: Option<&str>) -> bool {
    match value {
        Value::String(s) => {
            if key.is_some_and(|k| s.contains(k)) || sensitive_input(s) {
                return true;
            }
            // 工具结果和参数是 JSON 字符串。未注册工具时，Rig 还会在正文前加上工具名。
            let json = s
                .strip_prefix("[tool ")
                .and_then(|v| v.split_once("] "))
                .map_or(s.as_str(), |(_, content)| content)
                .trim_start();
            json.starts_with(['{', '['])
                && serde_json::from_str::<Value>(json).is_ok_and(|inner| blocked(&inner, key))
        }
        Value::Array(items) => items.iter().any(|item| blocked(item, key)),
        Value::Object(fields) => fields.values().any(|item| blocked(item, key)),
        _ => false,
    }
}

impl HttpMiddleware for Protect {
    fn before_request_body<'a>(
        &'a self,
        _: Exchange<'a>,
        headers: &'a HeaderMap,
        body: Bytes,
    ) -> WasmBoxedFuture<'a, http_client::Result<Bytes>> {
        Box::pin(async move {
            let key = headers
                .get("authorization")
                .and_then(|value| value.to_str().ok())
                .and_then(|value| value.strip_prefix("Bearer "))
                .filter(|key| key.len() >= 8);
            let rejected = || {
                http_client::Error::Permanent(std::io::Error::other("本次消息无法安全发送").into())
            };
            let request: Value = serde_json::from_slice(&body).map_err(|_| rejected())?;
            let messages = request.get("messages").ok_or_else(rejected)?;
            if blocked(messages, key) {
                return Err(blocked_error());
            }
            Ok(body)
        })
    }
}
