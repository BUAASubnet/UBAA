use base64::Engine as _;
use serde_json::{Value, json};

use super::HttpResponse;

pub(super) fn response(raw: &HttpResponse, capture: &str) -> Value {
    let (encoding, body) = match std::str::from_utf8(&raw.body) {
        Ok(text) => ("utf8", text.to_owned()),
        Err(_) => (
            "base64",
            base64::engine::general_purpose::STANDARD.encode(&raw.body),
        ),
    };
    json!({
        "status": raw.status, "url": raw.final_url, "headers": raw.headers,
        "body": body, "body_encoding": encoding,
        "body_bytes": raw.body.len(), "body_capture": capture,
    })
}
