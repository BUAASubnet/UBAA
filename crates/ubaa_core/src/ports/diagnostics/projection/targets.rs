use super::{AddressProjection, HIDDEN, HttpResponse, redact};
use crate::connection::{
    WEBVPN_HOST, WebVpnAddress, business_redirect_target, decode_webvpn_address,
};
use std::collections::BTreeMap;
use url::Url;

fn parse(raw: &str) -> Option<(Url, bool)> {
    let mut parsed = Url::parse(raw).ok()?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return None;
    }
    parsed.set_username("").ok()?;
    parsed.set_password(None).ok()?;
    match decode_webvpn_address(&parsed).ok()? {
        WebVpnAddress::Original => Some((parsed, false)),
        WebVpnAddress::InvalidWrapper => None,
        WebVpnAddress::Upstream(direct) => {
            let target = Url::parse(&direct).ok()?;
            matches!(target.scheme(), "http" | "https").then_some((target, true))
        }
    }
}

pub(super) fn upstream(raw: &str) -> Option<Url> {
    parse(raw).map(|(target, _)| target)
}

pub(in super::super) fn url(raw: &str, address: AddressProjection, pii: &[String]) -> String {
    let Some((target, wrapped)) = parse(raw) else {
        return HIDDEN.into();
    };
    if address == AddressProjection::Object {
        return target
            .host_str()
            .map_or_else(|| HIDDEN.into(), |host| format!("{host}/{HIDDEN}"));
    }
    let projected = direct_url(&target, pii);
    if wrapped {
        format!("WebVPN({WEBVPN_HOST}) → {projected}")
    } else {
        projected
    }
}

fn direct_url(target: &Url, pii: &[String]) -> String {
    let Some(host) = target.host_str() else {
        return HIDDEN.into();
    };
    let mut segments: Vec<_> = target.path().split('/').collect();
    if let Some(index) = dynamic_segment(host, &segments) {
        segments[index] = HIDDEN;
    }
    let path = redact::text(&segments.join("/"), pii);
    let authority = &target[url::Position::BeforeHost..url::Position::AfterPort];
    let mut result = format!("{}://{authority}{path}", target.scheme());
    let signin = host == "iclass.buaa.edu.cn"
        && matches!(
            target.path(),
            "/app/course/get_stu_course_sched.action" | "/app/course/stu_scan_sign.action"
        );
    for (index, (key, value)) in target.query_pairs().enumerate() {
        result.push(if index == 0 { '?' } else { '&' });
        result.extend(url::form_urlencoded::byte_serialize(
            redact::text(&key, pii).as_bytes(),
        ));
        result.push('=');
        if redact::query_key(&key, host == "repair.buaa.edu.cn")
            || (signin && matches!(key.as_ref(), "id" | "taskid"))
            || redact::text(&value, pii) != value
        {
            result.push_str(HIDDEN);
        } else {
            result.extend(url::form_urlencoded::byte_serialize(value.as_bytes()));
        }
    }
    result
}

fn dynamic_segment(host: &str, segments: &[&str]) -> Option<usize> {
    let segments = segments.strip_suffix(&[""]).unwrap_or(segments);
    match (host, segments) {
        ("bhpan.buaa.edu.cn", ["", "link", _] | ["", "folders", _, ..]) => Some(2),
        ("bhpan.buaa.edu.cn", ["", "api", "efast", "v1", "folders", _, ..]) => Some(5),
        ("bhpan.buaa.edu.cn", ["", "api", "efast", "v1", "quota", "doc-lib", _]) => Some(6),
        ("repair.buaa.edu.cn", ["", root, directory, _])
            if root.eq_ignore_ascii_case("Buaa")
                && directory.eq_ignore_ascii_case("DownloadPhoto") =>
        {
            Some(3)
        }
        ("print.lib.buaa.edu.cn", ["", "authcenter", "doAuth", _]) => Some(3),
        ("cgyy.buaa.edu.cn", ["", "api", "orders", id]) if *id != "mine" => Some(3),
        ("cgyy.buaa.edu.cn", ["", "venue-zhjs-server", "api", "orders", id]) if *id != "mine" => {
            Some(4)
        }
        ("i.buaa.edu.cn", ["", "api", "appeal", id])
            if !matches!(*id, "my_appreal" | "my_follow") =>
        {
            Some(3)
        }
        _ => None,
    }
}

fn redirect(current: &str, location: &str, address: AddressProjection, pii: &[String]) -> String {
    if Url::parse(location).is_ok() {
        return url(location, address, pii);
    }
    let Ok(target) = business_redirect_target(current, location) else {
        return HIDDEN.into();
    };
    // 现有解析会解包网关地址。显式包装的相对跳转保留网关标记。
    if let Ok(routed) = Url::parse(current).and_then(|base| base.join(location))
        && parse(routed.as_str()).is_some_and(|(direct, wrapped)| wrapped && direct == target)
    {
        return url(routed.as_str(), address, pii);
    }
    url(target.as_str(), address, pii)
}

pub(in super::super) fn credential_header(name: &str) -> bool {
    matches!(
        name.to_ascii_lowercase().as_str(),
        "cookie"
            | "set-cookie"
            | "authorization"
            | "proxy-authorization"
            | "x-api-key"
            | "x-auth-token"
            | "token"
    )
}

pub(super) fn headers(
    raw: &HttpResponse,
    address: AddressProjection,
    pii: &[String],
) -> BTreeMap<&'static str, Vec<String>> {
    let mut headers = BTreeMap::<_, Vec<_>>::new();
    for (key, values) in &raw.headers {
        if credential_header(key) {
            continue;
        }
        let name = match key.to_ascii_lowercase().as_str() {
            "content-type" => "Content-Type",
            "location" => "Location",
            "content-location" => "Content-Location",
            "content-length" => "Content-Length",
            "content-encoding" => "Content-Encoding",
            "server" => "Server",
            "date" => "Date",
            "cache-control" => "Cache-Control",
            "x-request-id" => "X-Request-Id",
            "x-trace-id" => "X-Trace-Id",
            _ => continue,
        };
        headers
            .entry(name)
            .or_default()
            .extend(values.iter().map(|value| {
                if matches!(name, "Location" | "Content-Location") {
                    redirect(&raw.final_url, value, address, pii)
                } else {
                    redact::text(value, pii)
                }
            }));
    }
    headers
}
