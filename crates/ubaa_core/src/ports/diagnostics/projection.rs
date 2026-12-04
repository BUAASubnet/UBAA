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

#[cfg(test)]
thread_local! {
    static TEST_PROJECTION_RUNS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

#[cfg(test)]
pub(super) fn response_projection_calls() -> usize {
    TEST_PROJECTION_RUNS.with(std::cell::Cell::get)
}

pub(super) fn response(raw: &HttpResponse, capture: &str, address: AddressProjection) -> Value {
    #[cfg(test)]
    TEST_PROJECTION_RUNS.with(|count| count.set(count.get() + 1));
    let headers = targets::headers(raw, address);
    let target = targets::upstream(&raw.final_url);
    let body = body::project(raw, target.as_ref());
    json!({
        "status": raw.status, "url": url(&raw.final_url, address),
        "headers": headers, "body": body.to_string(), "body_encoding": "utf8",
        "body_bytes": raw.body.len(), "body_capture": capture,
    })
}
