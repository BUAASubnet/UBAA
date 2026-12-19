//! Rig 编码前检查消息语义，发送前核对认证头与请求正文。
use crate::AiError;
use rig_agent::completion::PromptError;
use rig_core::{
    ProviderError,
    http_client::{self, Bytes, DynHttpClient, Exchange, HeaderMap, HttpClientExt, HttpMiddleware},
    wasm_compat::WasmBoxedFuture,
};
use rig_core::{
    completion::CompletionRequest,
    message::{AssistantContent, Message, UserContent},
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
    let key = (!key.is_empty()).then_some(key);
    let inspect = |value: Value| {
        if blocked(&value, key) {
            Err(Blocked)
        } else {
            Ok(())
        }
    };
    for message in &request.chat_history {
        match message.as_ref() {
            Message::System { content } => inspect(Value::String(content.clone()))?,
            Message::User { content } => {
                for part in content {
                    if !matches!(part, UserContent::Image(_)) {
                        inspect(serde_json::to_value(part).map_err(|_| Blocked)?)?;
                    }
                }
            }
            Message::Assistant(turn) => {
                for part in &turn.content {
                    match part {
                        AssistantContent::Text(text) => inspect(Value::String(text.text.clone()))?,
                        AssistantContent::Reasoning(reasoning) => {
                            inspect(Value::String(reasoning.text.clone()))?;
                        }
                        AssistantContent::ToolCall(call) => {
                            inspect(Value::String(
                                serde_json::to_string(&call.function.arguments)
                                    .map_err(|_| Blocked)?,
                            ))?;
                            inspect(serde_json::to_value(&call.function).map_err(|_| Blocked)?)?;
                        }
                        AssistantContent::Image(_) | AssistantContent::Opaque(_) => (),
                        _ => inspect(serde_json::to_value(part).map_err(|_| Blocked)?)?,
                    }
                }
            }
        }
    }
    inspect(serde_json::to_value((&request.documents, &request.tools)).map_err(|_| Blocked)?)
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
        exchange: Exchange<'a>,
        headers: &'a HeaderMap,
        body: Bytes,
    ) -> WasmBoxedFuture<'a, http_client::Result<Bytes>> {
        Box::pin(async move {
            if exchange.method == "GET"
                && exchange.uri.path().ends_with("/models")
                && body.is_empty()
            {
                return Ok(body);
            }
            let request: Value = serde_json::from_slice(&body).map_err(|_| blocked_error())?;
            if exchange.method != "POST"
                || !request
                    .as_object()
                    .is_some_and(|fields| fields.values().any(Value::is_array))
            {
                return Err(blocked_error());
            }
            let auth = ["authorization", "x-api-key", "x-goog-api-key"];
            if !auth.iter().any(|name| headers.contains_key(*name)) && blocked(&request, None) {
                return Err(blocked_error());
            }
            for name in auth {
                if let Some(header) = headers.get(name) {
                    let value = header.to_str().map_err(|_| blocked_error())?;
                    let key = if name == "authorization" {
                        value.strip_prefix("Bearer ").unwrap_or(value)
                    } else {
                        value
                    };
                    if !key.is_empty() && contains_key(&request, key) {
                        return Err(blocked_error());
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
