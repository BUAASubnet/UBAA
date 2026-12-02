use super::HttpResponse;
use serde_json::{Value, json};

mod body;
mod targets;

const HIDDEN: &str = "[已隐藏]";

pub(super) use targets::url;

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum AddressProjection {
    Route,
    Object,
}

pub(super) fn response(raw: &HttpResponse, capture: &str, address: AddressProjection) -> Value {
    let headers = targets::headers(raw, address);
    let target = targets::upstream(&raw.final_url);
    let body = body::project(raw, target.as_ref());
    json!({
        "status": raw.status, "url": url(&raw.final_url, address),
        "headers": headers, "body": body.to_string(), "body_encoding": "utf8",
        "body_bytes": raw.body.len(), "body_capture": capture,
    })
}
