use super::HttpResponse;
use serde_json::{Value, json};

mod body;
mod targets;

const HIDDEN: &str = "[已隐藏]";

pub(super) use targets::url;

pub(super) fn response(raw: &HttpResponse, capture: &str) -> Value {
    let headers = targets::headers(raw);
    let target = targets::upstream(&raw.final_url);
    let body = body::project(raw, target.as_ref());
    json!({
        "status": raw.status, "url": url(&raw.final_url),
        "headers": headers, "body": body.to_string(), "body_encoding": "utf8",
        "body_bytes": raw.body.len(), "body_capture": capture,
    })
}
