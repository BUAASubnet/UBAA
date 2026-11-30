use super::{HIDDEN, HttpResponse};
use crate::connection::{
    WEBVPN_HOST, business_redirect_target, from_webvpn_url, is_webvpn_protocol_segment,
};
use std::collections::BTreeMap;
use url::Url;

// 来自 Core 固定构造的认证与业务地址。资源 CDN 和对象传输主机不登记。
const HOSTS: &[&str] = &[
    WEBVPN_HOST,
    "10.212.28.38",
    "app.buaa.edu.cn",
    "bhpan.buaa.edu.cn",
    "booking.lib.buaa.edu.cn",
    "bykc.buaa.edu.cn",
    "byxt.buaa.edu.cn",
    "cgyy.buaa.edu.cn",
    "chaxun.icw.buaa.edu.cn",
    "classroom.msa.buaa.edu.cn",
    "gsmis.buaa.edu.cn",
    "i.buaa.edu.cn",
    "iclass.buaa.edu.cn",
    "icw.buaa.edu.cn",
    "it.buaa.edu.cn",
    "judge.buaa.edu.cn",
    "print.lib.buaa.edu.cn",
    "space.lib.buaa.edu.cn",
    "spoc.buaa.edu.cn",
    "sso.buaa.edu.cn",
    "uc.buaa.edu.cn",
    "ygdk.buaa.edu.cn",
    "yjapi.msa.buaa.edu.cn",
    "zfw.buaa.edu.cn",
];

fn parse(raw: &str) -> Option<(Url, bool)> {
    let mut parsed = Url::parse(raw).ok()?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return None;
    }
    parsed.set_username("").ok()?;
    parsed.set_password(None).ok()?;
    if parsed.host_str() != Some(WEBVPN_HOST) {
        return Some((parsed, false));
    }
    let direct = from_webvpn_url(parsed.as_str()).ok()?;
    if direct == parsed.as_str() {
        let resembles_wrapper = parsed
            .path()
            .split('/')
            .nth(1)
            .is_some_and(is_webvpn_protocol_segment);
        return (!resembles_wrapper).then_some((parsed, false));
    }
    let target = Url::parse(&direct).ok()?;
    matches!(target.scheme(), "http" | "https").then_some((target, true))
}

pub(super) fn upstream(raw: &str) -> Option<Url> {
    parse(raw).map(|(target, _)| target)
}

pub(in super::super) fn url(raw: &str) -> String {
    let Some((target, wrapped)) = parse(raw) else {
        return HIDDEN.into();
    };
    let projected = direct_url(&target);
    if wrapped {
        format!("WebVPN({WEBVPN_HOST}) → {projected}")
    } else {
        projected
    }
}

fn direct_url(target: &Url) -> String {
    let Some(host) = target.host_str().filter(|host| HOSTS.contains(host)) else {
        return HIDDEN.into();
    };
    let port = match (host, target.port()) {
        ("iclass.buaa.edu.cn", Some(port @ (8346 | 8347 | 8081 | 8181))) => format!(":{port}"),
        (_, _) => String::new(),
    };
    let path = target
        .path()
        .split('/')
        .map(path_segment)
        .collect::<Vec<_>>()
        .join("/");
    format!("{}://{host}{port}{path}", target.scheme())
}

fn path_segment(segment: &str) -> &str {
    if segment.is_empty()
        || route_word(segment)
        || segment.strip_prefix('v').is_some_and(|digits| {
            digits.len() <= 2
                && !digits.starts_with('0')
                && digits.parse::<u8>().is_ok_and(|n| (1..=99).contains(&n))
                && digits.bytes().all(|byte| byte.is_ascii_digit())
        })
        || segment.split_once('.').is_some_and(|(stem, ext)| {
            route_word(stem)
                && matches!(
                    ext,
                    "action" | "do" | "html" | "htm" | "jsp" | "php" | "aspx" | "ashx" | "json"
                )
        })
    {
        segment
    } else {
        HIDDEN
    }
}

fn route_word(stem: &str) -> bool {
    stem.len() <= 40
        && stem.as_bytes().first().is_some_and(u8::is_ascii_alphabetic)
        && stem
            .bytes()
            .all(|byte| byte.is_ascii_alphabetic() || matches!(byte, b'_' | b'-'))
}

fn redirect(current: &str, location: &str) -> String {
    if Url::parse(location).is_ok() {
        return url(location);
    }
    let Ok(target) = business_redirect_target(current, location) else {
        return HIDDEN.into();
    };
    // 现有解析会解包网关地址。显式包装的相对跳转保留网关标记。
    if let Ok(routed) = Url::parse(current).and_then(|base| base.join(location))
        && parse(routed.as_str()).is_some_and(|(direct, wrapped)| wrapped && direct == target)
    {
        return url(routed.as_str());
    }
    url(target.as_str())
}

fn content_type(value: &str) -> &'static str {
    match media_type(value).to_ascii_lowercase().as_str() {
        "application/json" => "application/json",
        "text/html" => "text/html",
        "text/plain" => "text/plain",
        "application/octet-stream" => "application/octet-stream",
        "application/pdf" => "application/pdf",
        "image/png" => "image/png",
        "image/jpeg" => "image/jpeg",
        _ => "其他",
    }
}

pub(super) fn media_type(value: &str) -> &str {
    value.split(';').next().unwrap_or("").trim()
}

pub(super) fn headers(raw: &HttpResponse) -> BTreeMap<&'static str, Vec<String>> {
    let mut headers = BTreeMap::<_, Vec<_>>::new();
    for (key, values) in &raw.headers {
        let (name, projected) = match key.to_ascii_lowercase().as_str() {
            "content-type" => (
                "Content-Type",
                values.iter().map(|v| content_type(v).into()).collect(),
            ),
            "location" | "content-location" => {
                let name = if key.eq_ignore_ascii_case("location") {
                    "Location"
                } else {
                    "Content-Location"
                };
                (
                    name,
                    values.iter().map(|v| redirect(&raw.final_url, v)).collect(),
                )
            }
            "content-encoding" => (
                "Content-Encoding",
                values
                    .iter()
                    .filter(|v| v.trim().eq_ignore_ascii_case("gzip"))
                    .map(|_| "gzip".into())
                    .collect(),
            ),
            _ => continue,
        };
        let projected: Vec<String> = projected;
        if !projected.is_empty() {
            headers.entry(name).or_default().extend(projected);
        }
    }
    headers
}
