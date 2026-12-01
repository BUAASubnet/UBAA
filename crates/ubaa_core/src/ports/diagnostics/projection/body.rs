use super::{HIDDEN, HttpResponse, targets::media_type};
use scraper::{ElementRef, Html};
use serde_json::{Value, json};
use url::Url;

mod fields;

pub(super) fn project(response: &HttpResponse, target: Option<&Url>) -> Value {
    let bytes = &response.body;
    let kind = response
        .header_first("Content-Type")
        .map_or_else(String::new, |value| media_type(value).to_ascii_lowercase());
    let mut category = match kind.as_str() {
        "text/html" | "application/xhtml+xml" => "html",
        "application/x-www-form-urlencoded" | "multipart/form-data" => "form",
        "application/json" => "invalid_json",
        "application/xml" | "text/xml" => "xml",
        "application/x-protobuf"
        | "application/octet-stream"
        | "application/pdf"
        | "image/png"
        | "image/jpeg" => "binary",
        _ => "text",
    };
    let html = if let Ok(text) = std::str::from_utf8(bytes) {
        let trimmed = text.trim_start();
        if matches!(category, "text" | "invalid_json") {
            if let Some(projected) = fields::project(trimmed, target) {
                return projected;
            }
            if trimmed.starts_with(['{', '[']) {
                category = "invalid_json";
            }
            if category == "text" {
                category = markup_kind(trimmed);
            }
        }
        (category == "html").then_some(text)
    } else {
        if category == "text" {
            category = "binary";
        }
        None
    };
    let mut summary =
        json!({"category": category, "body_bytes": bytes.len(), "empty": bytes.is_empty()});
    if let Some(html) = html.filter(|text| !text.is_empty()) {
        let mut skeleton = Skeleton::default();
        summary["root"] = json!(skeleton.node(Html::parse_document(html).root_element(), 1));
        summary["truncated"] = json!(skeleton.truncated);
    }
    summary
}

fn markup_kind(text: &str) -> &'static str {
    if text.starts_with("<?xml") {
        return "xml";
    }
    let tag = text
        .strip_prefix('<')
        .unwrap_or_default()
        .split(|ch: char| ch.is_ascii_whitespace() || ch == '>')
        .next()
        .unwrap_or_default()
        .to_ascii_lowercase();
    if matches!(
        tag.as_str(),
        "!doctype" | "html" | "head" | "body" | "form" | "div" | "table"
    ) {
        "html"
    } else {
        "text"
    }
}

#[derive(Default)]
struct Skeleton {
    nodes: usize,
    truncated: bool,
}

impl Skeleton {
    fn node(&mut self, element: ElementRef<'_>, depth: usize) -> Option<Value> {
        if depth > 32 || self.nodes == 2000 {
            self.truncated = true;
            return None;
        }
        self.nodes += 1;
        let tag = element.value().name();
        let mut node = json!({"tag": tag});
        for key in ["id", "class", "name"] {
            if let Some(value) = element.value().attr(key) {
                let safe = if value.len() <= 40
                    && value
                        .bytes()
                        .all(|byte| byte.is_ascii_alphabetic() || matches!(byte, b'_' | b'-'))
                {
                    value
                } else {
                    HIDDEN
                };
                node[key] = json!(safe);
            }
        }
        let mut children = Vec::new();
        if !matches!(tag, "script" | "style") {
            for child in element.child_elements() {
                if let Some(node) = self.node(child, depth + 1) {
                    children.push(node);
                } else {
                    break;
                }
            }
        }
        if !children.is_empty() {
            node["children"] = json!(children);
        }
        Some(node)
    }
}
