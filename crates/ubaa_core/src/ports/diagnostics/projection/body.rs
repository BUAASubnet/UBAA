use super::{HIDDEN, HttpResponse, redact};
use regex::{Captures, Regex};
use serde_json::{Value, json};
use std::sync::LazyLock;

const LIMIT: usize = 64 * 1024;
const TRUNCATED: &str = "...[已截断]";

pub(super) fn project(response: &HttpResponse, path: &str, pii: &[String]) -> String {
    let bytes = &response.body;
    let kind = response
        .header_first("Content-Type")
        .unwrap_or_default()
        .split(';')
        .next()
        .unwrap_or_default()
        .trim()
        .to_ascii_lowercase();
    let binary = matches!(
        kind.as_str(),
        "application/x-protobuf"
            | "application/octet-stream"
            | "application/pdf"
            | "application/zip"
    ) || kind.starts_with("image/")
        || kind.starts_with("audio/")
        || kind.starts_with("video/");
    let Some(text) = std::str::from_utf8(bytes).ok().filter(|_| !binary) else {
        return json!({"category":"binary", "body_bytes":bytes.len(), "empty":bytes.is_empty()})
            .to_string();
    };
    if path == "/wengine-vpn/cookie"
        || (path.ends_with("/oscompleteupload") && text.starts_with("--"))
    {
        return HIDDEN.into();
    }
    let mut projected = if let Ok(mut value) = serde_json::from_str(text) {
        sanitize_json(&mut value, path, pii);
        value.to_string()
    } else {
        sanitize_markup(text, path, pii)
    };
    if !path.eq_ignore_ascii_case("/PubBuaa/QueryIdData") && projected.len() > LIMIT {
        projected.truncate(projected.floor_char_boundary(LIMIT - TRUNCATED.len()));
        projected.push_str(TRUNCATED);
    }
    projected
}

fn cgyy_order_path(path: &str) -> bool {
    path.starts_with("/venue-zhjs-server/api/orders")
        || path.starts_with("/api/orders")
        || path.starts_with("/venue-zhjs-server/api/reservation/order/")
        || path.starts_with("/api/reservation/order/")
}

pub(in super::super) fn sanitize_json(value: &mut Value, path: &str, pii: &[String]) {
    match value {
        Value::Object(fields) => {
            for (key, field) in fields {
                let key = redact::normalized(key);
                let preserve_meter_address = key == "address"
                    && (path.eq_ignore_ascii_case("/PubBuaa/QueryIdData")
                        || path.eq_ignore_ascii_case("/BuaaPay/Meter"));
                if (!preserve_meter_address && redact::sensitive(&key))
                    || (cgyy_order_path(path)
                        && matches!(
                            key.as_str(),
                            "theme" | "remark" | "orderfile" | "processsessid"
                        ))
                    || (path == "/app/course/stu_scan_sign.action"
                        && key == "code"
                        && field
                            .as_str()
                            .is_some_and(|code| code.parse::<i64>().is_err()))
                    || matches!(
                        (path, key.as_str()),
                        (
                            "/api/uc/userinfo"
                                | "/serviceValidate"
                                | "/appou/person/search/queryPersonDetailInfoByPersonsn",
                            "name",
                        ) | ("/app/user/login.action" | "/sscv/getUserProfile", "id")
                            | ("/venue-zhjs-server/api/orders/lock/code", "data")
                            | ("/api/efast/v1/file/batchdownload", "url")
                            | (
                                "/app/course/get_sign_secret.action"
                                    | "/app/course/stu_scan_sign.action",
                                "taskid"
                            )
                    )
                {
                    if !field.is_null() && !field.as_str().is_some_and(str::is_empty) {
                        *field = Value::String(HIDDEN.into());
                    }
                } else {
                    sanitize_json(field, path, pii);
                }
            }
        }
        Value::Array(items) => {
            for item in items {
                sanitize_json(item, path, pii);
            }
        }
        Value::String(text) => {
            if text.contains("/stu_scan_sign.action?") {
                *text = HIDDEN.into();
            } else if text.trim_start().starts_with(['{', '['])
                && let Ok(mut nested) = serde_json::from_str(text)
            {
                sanitize_json(&mut nested, path, pii);
                *text = nested.to_string();
            } else {
                *text = sanitize_markup(text, path, pii);
            }
        }
        Value::Number(number) => {
            if let Some(number) = number.as_u64() {
                let digits = number.to_string();
                if pii.contains(&digits) || redact::personal_number(&digits) {
                    *value = Value::String(HIDDEN.into());
                }
            }
        }
        Value::Null | Value::Bool(_) => {}
    }
}

static TAG: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r#"(?is)<(?:input|meta)\b(?:[^>"']|"[^"]*"|'[^']*')*>"#).unwrap());
static ATTRIBUTE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)\s(type|name|value|content)\s*=\s*("[^"]*"|'[^']*'|[^\s>]+)"#).unwrap()
});
static CHALLENGE: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)captcha\s*=\s*\{[^}]*\}").unwrap());

fn sanitize_markup(text: &str, path: &str, pii: &[String]) -> String {
    const REPAIR_ROOT: &str = "/Buaa/";
    let repair = path
        .get(..REPAIR_ROOT.len())
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case(REPAIR_ROOT));
    if !text.contains('<') {
        return redact::markup_text(text, pii, repair);
    }
    let html = TAG.replace_all(text, |tag: &Captures<'_>| {
        let sensitive = ATTRIBUTE.captures_iter(&tag[0]).any(|attr| {
            let value = attr[2].trim_matches(['\'', '"']);
            if attr[1].eq_ignore_ascii_case("type") {
                return value.eq_ignore_ascii_case("password")
                    || (repair && value.eq_ignore_ascii_case("hidden"));
            }
            if !attr[1].eq_ignore_ascii_case("name") {
                return false;
            }
            let name = redact::normalized(value);
            redact::sensitive(&name)
                || name
                    .rsplit_once('$')
                    .is_some_and(|(_, field)| redact::sensitive(field))
        });
        if !sensitive {
            return tag[0].to_owned();
        }
        ATTRIBUTE
            .replace_all(&tag[0], |attr: &Captures<'_>| {
                if attr[1].eq_ignore_ascii_case("value") || attr[1].eq_ignore_ascii_case("content")
                {
                    format!(" {}=\"{HIDDEN}\"", &attr[1])
                } else {
                    attr[0].to_owned()
                }
            })
            .into_owned()
    });
    redact::markup_text(&CHALLENGE.replace_all(&html, HIDDEN), pii, repair)
}
