use super::{HttpResponse, Value};
use std::collections::BTreeMap;
use url::Url;

const HIDDEN: &str = "[已隐藏]";
fn private(key: &str) -> bool {
    matches!(
        key.to_ascii_lowercase().as_str(),
        "authorization"
            | "_token"
            | "ticket"
            | "signature"
            | "username"
            | "realname"
            | "lecturer_name"
            | "bind_id"
            | "timestamp"
            | "auth_key"
    )
}
fn private_query(key: &str, target: Option<&Url>, fragment_path: Option<&str>) -> bool {
    if private(key)
        || matches!(
            key.to_ascii_lowercase().as_str(),
            "sign" | "time" | "once" | "student" | "token"
        )
    {
        return true;
    }
    let Some(target) = target else {
        return false;
    };
    let fields: &[&str] = match (target.host_str(), target.path()) {
        (Some("sso.buaa.edu.cn"), "/captcha") => &["captchaId"],
        (Some("chaxun.icw.buaa.edu.cn"), "/gxzhcxzhb/login") => &["Userid", "Cypt", "Stamp"],
        (Some("ygdk.buaa.edu.cn"), "/") if matches!(fragment_path, None | Some("/home")) => {
            &["code"]
        }
        (Some("ygdk.buaa.edu.cn"), "/api/Front/Clockin/User/campusAppLogin") => &["code"],
        (Some("bhpan.buaa.edu.cn"), "/oauth2/signin") => &["login_challenge"],
        (Some("booking.lib.buaa.edu.cn"), "/h5/index.html" | "/v4/login/cas") => &["cas"],
        (Some("iclass.buaa.edu.cn"), "/") => &["loginName"],
        (Some("iclass.buaa.edu.cn"), "/app/user/login.action") => &["phone"],
        (Some("print.lib.buaa.edu.cn"), "/authcenter/toLoginPage") => &["targetPageUrl"],
        (
            Some("print.lib.buaa.edu.cn"),
            "/api/client/Auth/UniEntry" | "/client/new/cprintPc/cprint.html",
        ) => &["sessionId"],
        _ => &[],
    };
    fields.iter().any(|field| field.eq_ignore_ascii_case(key))
}
fn upstream_url(raw: &str) -> Option<Url> {
    let parsed = Url::parse(raw).ok()?;
    if parsed.host_str() == Some("d.buaa.edu.cn") {
        Url::parse(&crate::connection::from_webvpn_url(raw).ok()?).ok()
    } else {
        Some(parsed)
    }
}
pub(super) fn url(raw: &str) -> String {
    redact_url(raw, upstream_url(raw).as_ref())
}
fn redact_url(raw: &str, target: Option<&Url>) -> String {
    let (base, fragment) = raw
        .split_once('#')
        .map_or((raw, None), |(base, fragment)| (base, Some(fragment)));
    let mut output = base.split_once('?').map_or_else(
        || base.into(),
        |(path, query)| format!("{path}?{}", redact_pairs(query, target, None)),
    );
    if let Some(fragment) = fragment {
        output.push('#');
        if let Some((path, query)) = fragment
            .split_once('?')
            .filter(|(path, _)| !path.contains('='))
        {
            output.push_str(path);
            output.push('?');
            output.push_str(&redact_pairs(query, target, Some(path)));
        } else {
            output.push_str(&redact_pairs(fragment, target, Some("")));
        }
    }
    output
}
fn redact_pairs(query: &str, target: Option<&Url>, fragment_path: Option<&str>) -> String {
    let pairs = url::form_urlencoded::parse(query.as_bytes());
    if !pairs
        .clone()
        .any(|(key, value)| private_query(&key, target, fragment_path) || value.contains('?'))
    {
        return query.into();
    }
    let mut result = url::form_urlencoded::Serializer::new(String::new());
    for (key, value) in pairs {
        if private_query(&key, target, fragment_path) || value.contains('?') {
            result.append_pair(&key, HIDDEN);
        } else {
            result.append_pair(&key, &value);
        }
    }
    result.finish()
}
fn cookie(raw: &str, mask: &impl Fn(&str) -> bool, set_cookie: bool) -> String {
    raw.split(';')
        .enumerate()
        .map(|(index, field)| {
            if let Some((name, _)) = field.split_once('=')
                && (!set_cookie || index == 0)
                && mask(name.trim())
            {
                format!("{name}={HIDDEN}")
            } else {
                field.to_owned()
            }
        })
        .collect::<Vec<_>>()
        .join(";")
}
fn masks_all_cookies(url: &Url) -> bool {
    url.path().ends_with("/casapi/index.php")
        || matches!(
            url.host_str(),
            Some("yjapi.msa.buaa.edu.cn" | "classroom.msa.buaa.edu.cn")
        )
        || (url.host_str() == Some("d.buaa.edu.cn")
            && matches!(url.path(), "/wengine-vpn/cookie" | "/token-login"))
}
fn masks_cookie(name: &str, url: &Url) -> bool {
    match (url.host_str(), url.path()) {
        (Some("sso.buaa.edu.cn"), "/login" | "/logout") => name == "CASTGC",
        (
            Some("bhpan.buaa.edu.cn"),
            "/anyshare/oauth2/login/callback" | "/anyshare/oauth2/login/refreshToken",
        ) => name == "client.oauth2_token",
        (Some("bhpan.buaa.edu.cn"), path) if path == "/link" || path.starts_with("/link/") => {
            name.starts_with("link_token:")
        }
        (
            Some("it.buaa.edu.cn"),
            "/manage/common/login/index" | "/manage/common/cas_login/30001" | "/home/",
        ) => {
            matches!(name, "SESS_ID" | "CK_LC" | "CK_VL")
        }
        (Some("space.lib.buaa.edu.cn"), "/meta-local/opac/users/loans") => {
            name == "meta-opac.session"
        }
        (Some("space.lib.buaa.edu.cn"), "/meta-local/opac/cas/rosetta") => {
            matches!(name, "meta-opac.session" | "_zte_sid_")
        }
        (
            Some("print.lib.buaa.edu.cn"),
            "/client/new/cprintPc/cprint.html"
            | "/authcenter/toLoginPage"
            | "/api/client/Auth/SSOLogin"
            | "/api/client/Auth/UniEntry",
        ) => {
            matches!(name, "SESSIONID" | "OSESSIONID")
        }
        _ => false,
    }
}
pub(super) fn headers(request_url: &str, response: &HttpResponse) -> BTreeMap<String, Vec<String>> {
    let request_target = upstream_url(request_url);
    let response_target = (response.final_url != request_url)
        .then(|| upstream_url(&response.final_url))
        .flatten();
    let endpoints = [request_target, response_target];
    let mask_all = endpoints.iter().flatten().any(masks_all_cookies);
    let mask = |name: &str| {
        mask_all
            || matches!(name, "_token" | "sso_buaa_zhjs_token")
            || endpoints
                .iter()
                .flatten()
                .any(|url| masks_cookie(name, url))
    };
    response
        .headers
        .iter()
        .map(|(key, values)| {
            let name = key.to_ascii_lowercase();
            (
                key.clone(),
                values
                    .iter()
                    .map(|value| match name.as_str() {
                        "authorization" => HIDDEN.into(),
                        "location" | "content-location" => {
                            let target = upstream_url(value).or_else(|| {
                                crate::connection::business_redirect_target(
                                    &response.final_url,
                                    value,
                                )
                                .ok()
                            });
                            redact_url(value, target.as_ref())
                        }
                        "cookie" | "set-cookie" => cookie(value, &mask, name == "set-cookie"),
                        _ => value.clone(),
                    })
                    .collect(),
            )
        })
        .collect()
}
fn fields(value: &mut Value, private_field: &impl Fn(&str) -> bool) -> bool {
    match value {
        Value::Object(map) => {
            let mut changed = false;
            for (key, item) in map {
                if private_field(key) {
                    *item = Value::String(HIDDEN.into());
                    changed = true;
                } else {
                    changed |= fields(item, private_field);
                }
            }
            changed
        }
        Value::Array(items) => {
            let mut changed = false;
            for item in items {
                changed |= fields(item, private_field);
            }
            changed
        }
        Value::String(text) => {
            let trimmed = text.trim_start();
            if trimmed.starts_with(['[', '{'])
                && let Ok(mut nested) = serde_json::from_str::<Value>(trimmed)
                && fields(&mut nested, private_field)
            {
                *text = nested.to_string();
                return true;
            }
            if ["http://", "https://"].iter().any(|prefix| {
                trimmed
                    .get(..prefix.len())
                    .is_some_and(|start| start.eq_ignore_ascii_case(prefix))
            }) {
                let safe = url(text);
                if *text != safe {
                    *text = safe;
                    return true;
                }
            }
            false
        }
        _ => false,
    }
}
fn body_fields(target: &Url) -> &'static [&'static str] {
    match (target.host_str(), target.path()) {
        (Some("cgyy.buaa.edu.cn"), "/venue-zhjs-server/api/login") => &["access_token"],
        (Some("cgyy.buaa.edu.cn"), "/venue-zhjs-server/api/captcha/get") => &[
            "secretKey",
            "token",
            "originalImageBase64",
            "jigsawImageBase64",
        ],
        (Some("cgyy.buaa.edu.cn"), "/venue-zhjs-server/api/orders/lock/code") => {
            &["qrCode", "dueDate", "orderView"]
        }
        (Some("cgyy.buaa.edu.cn"), "/venue-zhjs-server/api/reservation/day/info")
        | (Some("chaxun.icw.buaa.edu.cn"), "/api-zhcx/login")
        | (Some("ygdk.buaa.edu.cn"), "/api/Front/Clockin/User/campusAppLogin")
        | (Some("booking.lib.buaa.edu.cn"), "/v4/login/user") => &["token"],
        (
            Some("bhpan.buaa.edu.cn"),
            "/api/efast/v1/file/osdownload" | "/api/efast/v1/file/osbeginupload",
        ) => &["authrequest"],
        (Some("bhpan.buaa.edu.cn"), "/api/efast/v1/file/osuploadpart") => &["authrequests"],
        (Some("bhpan.buaa.edu.cn"), "/api/efast/v1/file/batchdownload") => &["url"],
        (Some("bhpan.buaa.edu.cn"), path)
            if path == "/api/doc-share/v1/docs-shared-with-anyone"
                || path.starts_with("/api/shared-link/v1/document/folder/") =>
        {
            &["password"]
        }
        (Some("sso.buaa.edu.cn"), "/serviceValidate") => &["user", "employeeNumber", "name"],
        (Some("uc.buaa.edu.cn"), "/api/uc/userinfo") => {
            &["schoolid", "name", "phone", "idCardNumber", "email"]
        }
        (Some("byxt.buaa.edu.cn"), "/jwapp/sys/homeapp/api/home/currentUser.do") => &["userId"],
        (Some("bykc.buaa.edu.cn"), "/sscv/getUserProfile") => &["employeeId", "studentNo"],
        (Some("iclass.buaa.edu.cn"), "/app/user/login.action") => &["id", "sessionId"],
        (Some("print.lib.buaa.edu.cn"), "/api/client/Auth/Check") => &["szLogonName"],
        _ => &[],
    }
}

pub(super) fn body(request_url: &str, bytes: &[u8]) -> Option<String> {
    let path = upstream_url(request_url)?;
    if path.path() == "/wengine-vpn/cookie"
        || path.path().ends_with("/casapi/index.php")
        || path.path().ends_with("/getHxyTimestampAndSignature2")
        || path.path().ends_with("/get-bh-course-url")
        || matches!(
            (path.host_str(), path.path()),
            (Some("sso.buaa.edu.cn"), "/captcha")
                | (
                    Some("bhpan.buaa.edu.cn"),
                    "/api/efast/v1/file/oscompleteupload"
                )
        )
    {
        return Some(HIDDEN.into());
    }
    if path.host_str() == Some("sso.buaa.edu.cn") && path.path() == "/login" {
        let page = String::from_utf8_lossy(bytes);
        if page.contains("config.captcha") || crate::upstream::extract_execution(&page).is_some() {
            return Some(HIDDEN.into());
        }
    }
    let Ok(mut data) = serde_json::from_slice::<Value>(bytes) else {
        return [
            "/get-course-detail",
            "/get-sub-info",
            "/search-trans-result",
            "/intelligent-summary/detail",
            "/search-ppt",
        ]
        .iter()
        .any(|suffix| path.path().ends_with(suffix))
        .then(|| HIDDEN.into());
    };
    let scoped = body_fields(&path);
    let private_field =
        |key: &str| private(key) || scoped.iter().any(|field| field.eq_ignore_ascii_case(key));
    fields(&mut data, &private_field).then(|| data.to_string())
}
