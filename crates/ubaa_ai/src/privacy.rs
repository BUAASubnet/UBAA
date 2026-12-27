//! 发送前核对认证头与最终请求正文。
use crate::AiError;
use rig_core::{
    ProviderError,
    http_client::{self, Bytes, DynHttpClient, Exchange, HeaderMap, HttpClientExt, HttpMiddleware},
    wasm_compat::WasmBoxedFuture,
};

#[cfg(test)]
mod tests;

pub(crate) fn exempt(local: bool, key: &str) -> bool {
    key.is_empty()
        || local
            && (key.len() < 12
                || [
                    "ollama",
                    "lm-studio",
                    "lmstudio",
                    "not-needed",
                    "no-key",
                    "sk-no-key-required",
                    "dummy",
                    "placeholder",
                ]
                .iter()
                .any(|dummy| key.eq_ignore_ascii_case(dummy)))
}

pub(crate) fn configuration(
    address: &str,
    model: &str,
    key: &str,
    local: bool,
) -> Result<(), AiError> {
    if !exempt(local, key) && (address.contains(key) || model.contains(key)) {
        return Err(AiError::SensitiveInput);
    }
    Ok(())
}

struct Protect {
    local: bool,
}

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

fn blocked_error() -> http_client::Error {
    http_client::Error::Permanent(Box::new(Blocked))
}

pub(crate) fn guard(http: impl HttpClientExt + 'static, local: bool) -> DynHttpClient {
    DynHttpClient::new(http).with_middleware(Protect { local })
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
            let mut keys = [""; 3];
            for (index, name) in ["authorization", "x-api-key", "x-goog-api-key"]
                .into_iter()
                .enumerate()
            {
                if let Some(header) = headers.get(name) {
                    let value = header.to_str().map_err(|_| blocked_error())?;
                    let key = if name == "authorization" {
                        value.strip_prefix("Bearer ").unwrap_or(value)
                    } else {
                        value
                    };
                    if !exempt(self.local, key) && !keys[..index].contains(&key) {
                        keys[index] = key;
                    }
                }
            }
            if keys
                .into_iter()
                .any(|key| !key.is_empty() && body_contains_key(&body, key))
            {
                return Err(blocked_error());
            }
            Ok(body)
        })
    }
}

fn body_contains_key(body: &[u8], key: &str) -> bool {
    let contains = |needle: &[u8]| body.windows(needle.len()).any(|window| window == needle);
    if contains(key.as_bytes()) {
        return true;
    }
    if !key
        .bytes()
        .any(|byte| matches!(byte, b'"' | b'\\' | 0..=31))
    {
        return false;
    }
    let escaped = serde_json::to_vec(key).expect("字符串可序列化为 JSON");
    contains(&escaped[1..escaped.len() - 1])
}
