//! Rig 编码前检查模型密钥是否出现在消息中，发送前核对认证头与请求正文。
use crate::AiError;
use rig_agent::completion::PromptError;
use rig_core::completion::CompletionRequest;
use rig_core::{
    ProviderError,
    http_client::{self, Bytes, DynHttpClient, Exchange, HeaderMap, HttpClientExt, HttpMiddleware},
    wasm_compat::WasmBoxedFuture,
};
use serde_json::Value;

#[cfg(test)]
mod tests;

pub(crate) fn configuration(address: &str, model: &str, key: &str) -> Result<(), AiError> {
    if !key.is_empty() && (address.contains(key) || model.contains(key)) {
        return Err(AiError::SensitiveInput);
    }
    Ok(())
}

struct Protect;

#[derive(Debug)]
pub(crate) struct Blocked;

impl std::fmt::Display for Blocked {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("本次消息包含凭据，已停止发送")
    }
}

impl std::error::Error for Blocked {}

pub(crate) fn provider_blocked(error: &ProviderError) -> bool {
    matches!(error, ProviderError::Request(cause) if cause.is::<Blocked>())
        || matches!(error, ProviderError::Http(http) if matches!(http.as_ref(), http_client::Error::Permanent(cause) if cause.is::<Blocked>()))
}

pub(crate) fn is_blocked(error: &PromptError) -> bool {
    match error {
        PromptError::Provider(error) => provider_blocked(error),
        // 流式调用经 Rig 转成报告后不再保留原始错误类型。只比对本地传输错误，不看响应正文。
        PromptError::Report(report) if report.kind == rig_core::ErrorKind::Http => {
            report.message == ProviderError::from(blocked_error()).to_string()
        }
        PromptError::Report(report) if report.kind == rig_core::ErrorKind::Request => {
            report.message == ProviderError::request(Blocked).to_string()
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

pub(crate) fn outbound(request: &CompletionRequest, key: &str) -> Result<(), Blocked> {
    if key.is_empty() {
        return Ok(());
    }
    let payload = serde_json::to_value((&request.chat_history, &request.documents, &request.tools))
        .map_err(|_| Blocked)?;
    if contains_key(&payload, key) {
        return Err(Blocked);
    }
    Ok(())
}

impl HttpMiddleware for Protect {
    fn before_request_body<'a>(
        &'a self,
        _exchange: Exchange<'a>,
        headers: &'a HeaderMap,
        body: Bytes,
    ) -> WasmBoxedFuture<'a, http_client::Result<Bytes>> {
        Box::pin(async move {
            if body.is_empty() {
                return Ok(body);
            }
            for name in ["authorization", "x-api-key", "x-goog-api-key"] {
                if let Some(header) = headers.get(name) {
                    let value = header.to_str().map_err(|_| blocked_error())?;
                    let key = if name == "authorization" {
                        value.strip_prefix("Bearer ").unwrap_or(value)
                    } else {
                        value
                    };
                    if !key.is_empty() {
                        let request = serde_json::from_slice(&body).map_err(|_| blocked_error())?;
                        if contains_key(&request, key) {
                            return Err(blocked_error());
                        }
                    }
                }
            }
            Ok(body)
        })
    }
}

fn contains_key(value: &Value, key: &str) -> bool {
    match value {
        Value::String(text) => text.contains(key),
        Value::Array(items) => items.iter().any(|item| contains_key(item, key)),
        Value::Object(fields) => fields
            .iter()
            .any(|(name, item)| name.contains(key) || contains_key(item, key)),
        _ => false,
    }
}
