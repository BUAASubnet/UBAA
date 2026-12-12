//! 模型输入先检查用户原话，再通过 Rig 的传输钩子检查最终消息，覆盖工具回传和独立提取请求。
use crate::AiError;
use rig_core::{
    http_client::{self, Bytes, DynHttpClient, Exchange, HeaderMap, HttpClientExt, HttpMiddleware},
    wasm_compat::WasmBoxedFuture,
};
use serde_json::Value;

#[cfg(test)]
mod tests;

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

pub(crate) fn guard(http: impl HttpClientExt + 'static) -> DynHttpClient {
    DynHttpClient::new(http).with_middleware(Protect)
}

fn blocked(value: &Value, key: Option<&str>) -> bool {
    match value {
        Value::String(s) => key.is_some_and(|k| s.contains(k)) || sensitive_input(s),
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
                return Err(rejected());
            }
            Ok(body)
        })
    }
}
