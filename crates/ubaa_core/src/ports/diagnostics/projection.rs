use super::HttpResponse;
use serde_json::{Value, json};

mod body;
mod redact;
mod targets;

const HIDDEN: &str = "[已隐藏]";

pub(super) use body::sanitize_json;
pub(super) use targets::{credential_header, url};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum AddressProjection {
    Route,
    Object,
}

#[cfg(test)]
thread_local! {
    static TEST_PROJECTION_RUNS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(super) fn response_projection_calls() -> usize {
    TEST_PROJECTION_RUNS.with(std::cell::Cell::get)
}

pub(super) fn response(
    raw: &HttpResponse,
    capture: &str,
    address: AddressProjection,
    pii: &[String],
) -> Value {
    #[cfg(test)]
    TEST_PROJECTION_RUNS.with(|count| count.set(count.get() + 1));
    let headers = targets::headers(raw, address, pii);
    let target = targets::upstream(&raw.final_url);
    let body = if capture == "omitted_too_large" {
        String::new()
    } else {
        body::project(raw, target.as_ref().map_or("", url::Url::path), pii)
    };
    json!({
        "status": raw.status, "url": url(&raw.final_url, address, pii),
        "headers": headers, "body": body, "body_encoding": "utf8",
        "body_bytes": raw.body.len(), "body_capture": capture,
    })
}
