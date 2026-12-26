//! 随手拍入口导航、动态 `pn`、URL 校验与响应判定。

use crate::domain::{ConnectionMode, RepairKind};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use url::Url;

pub(super) const HOST: &str = "repair.buaa.edu.cn";
pub(super) const ENTRY_PATH: &str = "/Buaa/BuaaIndex.aspx";
pub(super) const AJAX_PATH: &str = "/Ajax/UserRequestService.ashx";
pub(super) const REPAIR_LIST_PATH: &str = "/Buaa/FwList.aspx";
pub(super) const REQUEST_LIST_PATH: &str = "/Buaa/tsList.aspx";
pub(super) const DETAIL_PATH: &str = "/Buaa/ProcessInfo.aspx";
pub(super) const DOWNLOAD_PATH: &str = "/Buaa/ImageDownload.aspx";
pub(super) const REPAIR_FORM_PATH: &str = "/Buaa/fwsq.aspx";
pub(super) const REQUEST_FORM_PATH: &str = "/Buaa/Tsjy.aspx";
pub(super) const COMMENT_PATH: &str = "/Buaa/comment.aspx";

const ENTRY_URL: &str = "https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx";
const MAX_PN_LEN: usize = 512;

#[track_caller]
pub(super) fn invalid_response() -> UbaaError {
    invalid_response_with("structure_changed")
}

#[track_caller]
pub(super) fn invalid_response_with(reason: &'static str) -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "随手拍返回了无法识别的页面",
    )
    .with_diagnostic("parse", reason)
}

#[track_caller]
pub(super) fn invalid_input(message: &'static str) -> UbaaError {
    UbaaError::new(ErrorCode::InvalidInput, ErrorKind::Input, false, message)
}

#[track_caller]
pub(super) fn authentication_required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "随手拍需要认证",
    )
    .with_diagnostic("response", "authentication_required")
    .with_main_session_invalidated()
}

pub(super) fn invalid_target() -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "目标记录已变化，请刷新列表后重试",
    )
    .with_diagnostic("target", "not_found")
}

pub(super) fn outcome_unknown(message: &'static str) -> UbaaError {
    UbaaError::outcome_unknown(message)
}

pub(super) fn is_valid_pn(value: &str) -> bool {
    let len = value.len();
    (1..=MAX_PN_LEN).contains(&len)
        && value.bytes().all(|byte| {
            byte.is_ascii_graphic() && !matches!(byte, b'&' | b'#' | b'?' | b'"' | b'\'')
        })
}

fn decoded_direct_url(raw: &str) -> Option<Url> {
    let raw_url = Url::parse(raw).ok()?;
    let host = raw_url.host_str()?.to_ascii_lowercase();
    if host == "d.buaa.edu.cn" {
        if !crate::connection::is_valid_webvpn_gateway(&raw_url) {
            return None;
        }
        let decoded = crate::connection::from_webvpn_url(raw).ok()?;
        return Url::parse(&decoded).ok().filter(|url| {
            url.host_str()
                .is_some_and(|host| host.eq_ignore_ascii_case(HOST))
        });
    }
    if host == HOST { Some(raw_url) } else { None }
}

fn host_is_gateway_login(raw: &str) -> bool {
    let Ok(raw_url) = Url::parse(raw) else {
        return false;
    };
    raw_url
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn"))
        && !crate::connection::is_valid_webvpn_gateway(&raw_url)
}

fn location_targets_login(response: &HttpResponse) -> bool {
    let Some(location) = response.header_first("location") else {
        return false;
    };
    let Ok(base) = Url::parse(&response.final_url) else {
        return true;
    };
    let Ok(target) = base.join(location) else {
        return true;
    };
    let target_raw = target.as_str().to_owned();
    let target_direct = decoded_direct_url(&target_raw).unwrap_or_else(|| target.clone());
    if target_direct
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"))
    {
        return true;
    }
    if host_is_gateway_login(&target_raw) {
        return true;
    }
    target_direct.path().eq_ignore_ascii_case(ENTRY_PATH)
}

pub(super) fn detect_auth(response: &HttpResponse) -> bool {
    if response.status == 401 {
        return true;
    }
    if decoded_direct_url(&response.final_url).is_some_and(|url| {
        url.host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"))
    }) || Url::parse(&response.final_url).is_ok_and(|url| {
        url.host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"))
    }) {
        return true;
    }
    if host_is_gateway_login(&response.final_url) || location_targets_login(response) {
        return true;
    }
    let text = String::from_utf8_lossy(&response.body);
    text.contains("input name=\"execution\"")
        || text.contains("统一身份认证")
        || text.contains("请先进行客户认证！")
}

pub(super) fn ensure_not_auth(response: &HttpResponse) -> Result<()> {
    if detect_auth(response) {
        return Err(authentication_required());
    }
    Ok(())
}

pub(super) fn check_read_status(response: &HttpResponse) -> Result<()> {
    ensure_not_auth(response)?;
    if response.status != 200 {
        return Err(super::super::http::http_status_error(response, "随手拍")
            .with_main_session_invalidated());
    }
    Ok(())
}

pub(super) fn validate_final_url(
    response: &HttpResponse,
    mode: ConnectionMode,
    expected_path: &str,
    require_query_auth: bool,
) -> Result<Url> {
    let raw = Url::parse(&response.final_url).map_err(|_| invalid_response())?;
    let raw_host = raw
        .host_str()
        .ok_or_else(invalid_response)?
        .to_ascii_lowercase();
    let direct = match mode {
        ConnectionMode::Direct => {
            if raw_host != HOST || raw.scheme() != "https" {
                return Err(invalid_response());
            }
            raw.clone()
        }
        ConnectionMode::WebVpn => {
            if raw_host != "d.buaa.edu.cn"
                || raw.scheme() != "https"
                || !crate::connection::is_valid_webvpn_gateway(&raw)
            {
                return Err(invalid_response());
            }
            decoded_direct_url(&response.final_url).ok_or_else(invalid_response)?
        }
    };
    if !direct.username().is_empty()
        || direct.password().is_some()
        || direct.port().is_some()
        || direct.fragment().is_some()
        || direct.path() != expected_path
    {
        return Err(invalid_response());
    }
    if require_query_auth && query_auth_pn(&direct).is_none() {
        return Err(invalid_response_with("missing_autologin"));
    }
    Ok(direct)
}

pub(super) fn query_auth_pn(direct: &Url) -> Option<String> {
    let mut source_ok = false;
    let mut pn: Option<String> = None;
    for (key, value) in direct.query_pairs() {
        match key.as_ref() {
            "source" => {
                if source_ok || value != "autologin" {
                    return None;
                }
                source_ok = true;
            }
            "pn" => {
                if pn.is_some() || !is_valid_pn(&value) {
                    return None;
                }
                pn = Some(value.into_owned());
            }
            _ => {}
        }
    }
    source_ok.then_some(pn).flatten()
}

pub(super) fn validate_entry_url(response: &HttpResponse, mode: ConnectionMode) -> Result<Url> {
    let direct = validate_final_url(response, mode, ENTRY_PATH, false)?;
    Ok(direct)
}

pub(super) async fn fresh_entry(runtime: &mut ClientRuntime) -> Result<String> {
    let request_url = runtime.url(ENTRY_URL)?;
    let response =
        super::super::http::get_with_redirects(runtime, request_url, &[], "repair").await?;
    ensure_not_auth(&response)?;
    if response.status != 200 {
        return Err(super::super::http::http_status_error(&response, "随手拍")
            .with_main_session_invalidated());
    }
    let direct = validate_entry_url(&response, runtime.mode())?;
    let mut pn = None;
    for (key, value) in direct.query_pairs() {
        if key == "pn" && is_valid_pn(&value) {
            if pn.is_some() {
                return Err(invalid_response_with("duplicate_pn"));
            }
            pn = Some(value.into_owned());
        }
    }
    if let Some(pn) = pn {
        return Ok(pn);
    }
    let text = String::from_utf8_lossy(&response.body);
    super::parser::extract_pn_from_html(&text).ok_or_else(|| invalid_response_with("missing_pn"))
}

pub(super) fn direct_business_url(path: &str, params: &[(&str, &str)], pn: &str) -> Result<String> {
    if !is_valid_pn(pn) {
        return Err(invalid_response_with("missing_pn"));
    }
    let mut url = Url::parse(&format!("https://{HOST}{path}")).map_err(|_| invalid_response())?;
    {
        let mut query = url.query_pairs_mut();
        for (key, value) in params {
            if *key != "source" && *key != "pn" {
                query.append_pair(key, value);
            }
        }
        query.append_pair("source", "autologin");
        query.append_pair("pn", pn);
    }
    Ok(url.to_string())
}

pub(super) fn build_business_url(
    runtime: &ClientRuntime,
    path: &str,
    params: &[(&str, &str)],
    pn: &str,
) -> Result<String> {
    let direct = direct_business_url(path, params, pn)?;
    runtime.url(&direct)
}

pub(super) fn encode_form(pairs: &[(String, String)]) -> Vec<u8> {
    url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(
            pairs
                .iter()
                .map(|(key, value)| (key.as_str(), value.as_str())),
        )
        .finish()
        .into_bytes()
}

pub(super) fn form_request(url: String, form: &[(String, String)]) -> HttpRequest {
    let mut request = HttpRequest::post(url, encode_form(form));
    request.headers.insert(
        "Content-Type".into(),
        "application/x-www-form-urlencoded".into(),
    );
    request
}

pub(super) async fn get_business(
    runtime: &mut ClientRuntime,
    path: &str,
    params: &[(&str, &str)],
    pn: &str,
) -> Result<HttpResponse> {
    let url = build_business_url(runtime, path, params, pn)?;
    let response = runtime.request(HttpRequest::get(url)).await?;
    check_read_status(&response)?;
    validate_final_url(&response, runtime.mode(), path, true)?;
    Ok(response)
}

pub(super) async fn post_form_business(
    runtime: &mut ClientRuntime,
    path: &str,
    form: &[(String, String)],
    pn: &str,
) -> Result<HttpResponse> {
    let url = build_business_url(runtime, path, &[], pn)?;
    let response = runtime.request(form_request(url, form)).await?;
    check_read_status(&response)?;
    validate_final_url(&response, runtime.mode(), path, true)?;
    Ok(response)
}

pub(super) async fn post_ajax(
    runtime: &mut ClientRuntime,
    method: &str,
    extra: &[(&str, &str)],
    pn: &str,
) -> Result<HttpResponse> {
    let direct = format!("https://{HOST}{AJAX_PATH}");
    let url = runtime.url(&direct)?;
    let mut form: Vec<(String, String)> =
        vec![("Method".into(), method.into()), ("pn".into(), pn.into())];
    for (key, value) in extra {
        form.push(((*key).into(), (*value).into()));
    }
    let mut request = form_request(url, &form);
    request.headers.insert(
        "Content-Type".into(),
        "application/x-www-form-urlencoded; charset=UTF-8".into(),
    );
    request
        .headers
        .insert("X-Requested-With".into(), "XMLHttpRequest".into());
    let response = runtime.request(request).await?;
    check_read_status(&response)?;
    validate_final_url(&response, runtime.mode(), AJAX_PATH, false)?;
    Ok(response)
}

pub(super) fn same_direct_url(actual_raw: &str, expected_direct: &str) -> bool {
    let (Some(actual), Ok(expected)) =
        (decoded_direct_url(actual_raw), Url::parse(expected_direct))
    else {
        return false;
    };
    if actual.scheme() != expected.scheme()
        || actual.host_str() != expected.host_str()
        || actual.port() != expected.port()
        || actual.path() != expected.path()
        || !actual.username().is_empty()
        || actual.password().is_some()
        || actual.fragment().is_some()
        || expected.fragment().is_some()
    {
        return false;
    }
    let mut actual_pairs: Vec<(String, String)> = actual
        .query_pairs()
        .map(|(key, value)| (key.into_owned(), value.into_owned()))
        .collect();
    let mut expected_pairs: Vec<(String, String)> = expected
        .query_pairs()
        .map(|(key, value)| (key.into_owned(), value.into_owned()))
        .collect();
    actual_pairs.sort();
    expected_pairs.sort();
    actual_pairs == expected_pairs
}

pub(super) fn ensure_business_url_parts(
    direct: &Url,
    path: &str,
    expected_params: &[(&str, &str)],
    pn: &str,
) -> Result<()> {
    if direct.path() != path || query_auth_pn(direct).as_deref() != Some(pn) {
        return Err(invalid_response());
    }
    for (key, value) in expected_params {
        let matches: Vec<_> = direct
            .query_pairs()
            .filter(|(candidate, _)| candidate == key)
            .collect();
        if matches.len() != 1 || matches[0].1 != *value {
            return Err(invalid_response());
        }
    }
    Ok(())
}

pub(super) fn list_path(kind: RepairKind) -> &'static str {
    match kind {
        RepairKind::Repair => REPAIR_LIST_PATH,
        RepairKind::Request => REQUEST_LIST_PATH,
    }
}
