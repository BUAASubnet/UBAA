//! 校园功能复用的会话检查、HTTP 编排与响应判定。

use crate::connection::{self, is_valid_webvpn_gateway};
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use url::Url;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum RedirectReject {
    MissingLocation,
    InvalidUrl,
    InvalidGateway,
    InvalidWrapper,
}

pub(crate) enum AuthRedirectStep<T> {
    Continue(Url),
    Done(T),
}

pub(crate) fn is_redirect_status(status: u16) -> bool {
    matches!(status, 301 | 302 | 303 | 307 | 308)
}

pub(crate) fn is_gateway_host(url: &Url) -> bool {
    url.host_str().is_some_and(|host| {
        host.trim_end_matches('.')
            .eq_ignore_ascii_case(connection::WEBVPN_HOST)
    })
}

pub(crate) fn unwrap_route_target(
    raw: &str,
    mode: ConnectionMode,
) -> std::result::Result<Url, RedirectReject> {
    let url = Url::parse(raw).map_err(|_| RedirectReject::InvalidUrl)?;
    if !is_gateway_host(&url) {
        return Ok(url);
    }
    resolve_auth_redirect_url(raw, raw, mode, false)
}

/// 只解包一层。普通相对路径以业务地址为基址，网关根相对包装由连接层识别。
pub(crate) fn resolve_auth_redirect_url(
    current_routed: &str,
    location: &str,
    mode: ConnectionMode,
    allow_direct_unwrapping: bool,
) -> std::result::Result<Url, RedirectReject> {
    let outer = Url::parse(current_routed)
        .and_then(|base| base.join(location))
        .map_err(|_| RedirectReject::InvalidUrl)?;
    if is_gateway_host(&outer)
        && (!is_valid_webvpn_gateway(&outer)
            || (mode == ConnectionMode::Direct && !allow_direct_unwrapping))
    {
        return Err(RedirectReject::InvalidGateway);
    }
    let target = connection::business_redirect_target(current_routed, location)
        .map_err(|_| RedirectReject::InvalidWrapper)?;
    if is_gateway_host(&target) {
        return Err(RedirectReject::InvalidWrapper);
    }
    Ok(target)
}

pub(crate) fn response_redirect_url(
    response: &HttpResponse,
    mode: ConnectionMode,
    allow_direct_unwrapping: bool,
) -> std::result::Result<Url, RedirectReject> {
    let location = response
        .header_first("location")
        .ok_or(RedirectReject::MissingLocation)?;
    resolve_auth_redirect_url(&response.final_url, location, mode, allow_direct_unwrapping)
}

pub(crate) fn upgrade_sso_http(url: &mut Url) {
    if url.scheme() == "http"
        && connection::is_valid_auth_target(url, &["sso.buaa.edu.cn"], false, &[])
    {
        url.set_scheme("https").expect("HTTP 地址可切换为 HTTPS");
    }
}

/// 每跳从直连地址按当前路线构造请求。业务在返回 Continue 前校验下一跳。
pub(crate) async fn follow_auth_redirects<T, G, S>(
    runtime: &mut ClientRuntime,
    initial: Url,
    headers: &[(&str, &str)],
    max_hops: usize,
    guard: G,
    mut step: S,
) -> Result<Option<T>>
where
    G: Fn(&ClientRuntime) -> Result<()>,
    S: FnMut(&Url, &str, &HttpResponse) -> Result<AuthRedirectStep<T>>,
{
    require_session(runtime)?;
    let mut current = initial;
    for _ in 0..max_hops {
        let expected = runtime.url(current.as_str())?;
        let mut request = HttpRequest::get(&expected);
        for &(name, value) in headers {
            request = request.with_header(name, value);
        }
        let response = runtime.request_with_pre_send_check(request, &guard).await?;
        guard(runtime)?;
        if response.final_url == expected {
            check_primary_auth(runtime, &response, &expected)?;
        }
        match step(&current, &expected, &response)? {
            AuthRedirectStep::Continue(next) => current = next,
            AuthRedirectStep::Done(value) => return Ok(Some(value)),
        }
    }
    Ok(None)
}

pub(super) fn is_webvpn_gateway_login(target: &Url) -> bool {
    is_valid_webvpn_gateway(target)
        && target.path() == "/login"
        && target.query().is_none()
        && target.fragment().is_none()
}

pub(crate) fn is_webvpn_gateway_login_redirect(
    runtime: &ClientRuntime,
    response: &HttpResponse,
    expected_url: &str,
) -> bool {
    runtime.mode() == ConnectionMode::WebVpn
        && response.status == 302
        && response.header_first("location").is_some_and(|location| {
            Url::parse(expected_url)
                .and_then(|base| base.join(location))
                .is_ok_and(|target| is_webvpn_gateway_login(&target))
        })
}

pub(super) fn has_cas_login_form(text: &str) -> bool {
    if !text.contains("execution") {
        return false;
    }
    if crate::upstream::extract_execution(text).is_some() {
        return true;
    }
    // execution 控件没有值时，还需同一表单内的密码框。
    let selector = scraper::Selector::parse("form:has(input[name=execution]) input[type=password]")
        .expect("固定的 CAS 表单选择器");
    scraper::Html::parse_document(text)
        .select(&selector)
        .next()
        .is_some()
}

pub(crate) fn is_sso_login_response(target_url: &str, response: &HttpResponse) -> bool {
    matches!(response.status, 200 | 401)
        && crate::connection::from_webvpn_url(target_url)
            .ok()
            .and_then(|direct| Url::parse(&direct).ok())
            .is_some_and(|target| {
                target.path() == "/login"
                    && crate::connection::is_valid_auth_target(
                        &target,
                        &["sso.buaa.edu.cn"],
                        true,
                        &[],
                    )
            })
        && (response.status == 401 || has_cas_login_form(&String::from_utf8_lossy(&response.body)))
}

fn gateway_session_required(status: u16) -> UbaaError {
    UbaaError::authentication_required("WebVPN 网关会话需要恢复")
        .with_main_session_invalidated()
        .with_diagnostic("authentication", "gateway_session_required")
        .with_http_status(status)
}

pub(crate) fn check_primary_auth(
    runtime: &ClientRuntime,
    response: &HttpResponse,
    expected_url: &str,
) -> Result<()> {
    if is_webvpn_gateway_login_redirect(runtime, response, expected_url) {
        return Err(gateway_session_required(response.status));
    }
    if is_sso_login_response(&response.final_url, response) {
        return Err(UbaaError::authentication_required("SSO 会话需要恢复")
            .with_main_session_invalidated()
            .with_diagnostic("authentication", "sso_login_required")
            .with_http_status(response.status));
    }
    Ok(())
}

/// 只读取当前业务需要的 Cookie，不将网关快照写入会话。
pub(super) async fn webvpn_cookie(
    runtime: &mut ClientRuntime,
    host: &str,
    path: &str,
    name: &str,
    referer: Option<String>,
    invalid: fn() -> UbaaError,
) -> Result<Option<String>> {
    let timestamp = runtime
        .now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|_| invalid())?
        .as_millis()
        .to_string();
    let mut url = Url::parse("https://d.buaa.edu.cn/wengine-vpn/cookie").expect("固定网关地址");
    url.query_pairs_mut().extend_pairs([
        ("method", "get"),
        ("host", host),
        ("scheme", "https"),
        ("path", path),
        ("vpn_timestamp", &timestamp),
    ]);
    let mut request = HttpRequest::get(url.as_str());
    if let Some(referer) = referer {
        request = request.with_header("Referer", referer);
    }
    let response = runtime.request(request).await?;
    check_primary_auth(runtime, &response, url.as_str())?;
    if response.status != 200 || response.final_url != url.as_str() {
        return Err(invalid());
    }
    let body = std::str::from_utf8(&response.body).map_err(|_| invalid())?;
    Ok(snapshot_cookie(body, name).map(str::to_owned))
}

fn snapshot_cookie<'a>(body: &'a str, name: &str) -> Option<&'a str> {
    body.split(';').find_map(|part| {
        let (key, value) = part.split_once('=')?;
        let value = value.trim();
        (key.trim() == name && !value.is_empty()).then_some(value)
    })
}

#[test]
fn 网关快照按完整名称取值并保留等号() {
    let body = "other_id=1; flag; id = abc== ; extra=2";
    assert_eq!(snapshot_cookie(body, "id"), Some("abc=="));
    assert_eq!(snapshot_cookie("id= ; flag", "id"), None);
}

pub(crate) fn require_session(runtime: &ClientRuntime) -> Result<()> {
    if runtime.has_local_session() {
        Ok(())
    } else {
        Err(UbaaError::new(
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            false,
            "需要认证",
        ))
    }
}

pub(crate) async fn get_with_headers(
    runtime: &mut ClientRuntime,
    url: String,
    headers: &[(&str, &str)],
) -> Result<HttpResponse> {
    require_session(runtime)?;
    let mut request = HttpRequest::get(url);
    for (name, value) in headers {
        request.headers.insert((*name).into(), (*value).into());
    }
    runtime.request(request).await
}

/// 跟随本地业务门户探测使用的有界、主机白名单重定向。
pub(crate) async fn get_with_redirects(
    runtime: &mut ClientRuntime,
    url: String,
    headers: &[(&str, &str)],
    feature: &str,
) -> Result<HttpResponse> {
    require_session(runtime)?;
    let mut current = url;
    for hop in 0..8 {
        let mut request = HttpRequest::get(current.clone());
        for (name, value) in headers {
            request.headers.insert((*name).into(), (*value).into());
        }
        let response = if matches!(feature, "杭州空间预约" | "杭州校园卡") {
            crate::features::campus_scope::run_isolated_campus_request(
                runtime,
                request,
                crate::features::campus_scope::REGIONAL_TIMEOUT,
            )
            .await?
        } else {
            runtime.request(request).await?
        };
        if is_webvpn_gateway_login_redirect(runtime, &response, &current) {
            return Err(gateway_session_required(response.status));
        }
        if !(300..400).contains(&response.status) {
            if feature == "研讨室预约" {
                tracing::debug!(
                    target: "ubaa::cgyy",
                    feature = "cgyy",
                    route = ?runtime.mode(),
                    operation = "business_login.sso",
                    redirect_hops = hop,
                    status = response.status,
                    final_url = %safe_feature_url(&response.final_url),
                    "Cgyy SSO 重定向结束"
                );
            }
            return Ok(response);
        }
        let location = response
            .header_first("location")
            .ok_or_else(|| feature_redirect_error(feature))?;
        let next =
            resolve_feature_redirect(&response.final_url, location, runtime.mode(), feature)?;
        if feature == "研讨室预约" {
            tracing::debug!(
                target: "ubaa::cgyy",
                feature = "cgyy",
                route = ?runtime.mode(),
                operation = "business_login.sso",
                redirect_hop = hop + 1,
                status = response.status,
                from_url = %safe_feature_url(&response.final_url),
                to_url = %safe_feature_url(&next),
                "Cgyy SSO 跟随重定向"
            );
        }
        current = next;
    }
    Err(feature_redirect_error(feature))
}

fn safe_feature_url(value: &str) -> String {
    crate::logging::safe_url(value)
}

pub(super) fn resolve_feature_redirect(
    current: &str,
    location: &str,
    mode: crate::domain::ConnectionMode,
    feature: &str,
) -> Result<String> {
    let target = crate::connection::upstream_redirect_target(current, location)
        .map_err(|_| feature_redirect_error(feature))?;
    let Some(host) = target.host_str() else {
        return Err(feature_redirect_error(feature));
    };
    if !matches!(target.scheme(), "http" | "https")
        || !target.username().is_empty()
        || target.password().is_some()
    {
        return Err(feature_redirect_error(feature));
    }
    if !(matches!(
        host.to_ascii_lowercase().as_str(),
        "sso.buaa.edu.cn"
            | "uc.buaa.edu.cn"
            | "byxt.buaa.edu.cn"
            | "app.buaa.edu.cn"
            | "spoc.buaa.edu.cn"
            | "judge.buaa.edu.cn"
            | "cgyy.buaa.edu.cn"
            | "d.buaa.edu.cn"
    ) || (matches!(feature, "研究生课表" | "GSMIS")
        && host.eq_ignore_ascii_case("gsmis.buaa.edu.cn"))
        || (feature == "杭州空间预约"
            && matches!(
                host.to_ascii_lowercase().as_str(),
                "hzsso.buaa.edu.cn" | "hzsm.buaa.edu.cn"
            ))
        || (feature == "repair" && host.eq_ignore_ascii_case("repair.buaa.edu.cn"))
        || (feature == crate::features::campus::HANGZHOU_CARD_FEATURE
            && (host.eq_ignore_ascii_case("hzsso.buaa.edu.cn")
                || (host == crate::features::campus::HANGZHOU_CARD_HOST
                    && target.port() == Some(18080)))))
    {
        return Err(feature_redirect_error(feature));
    }
    let is_gateway = host.eq_ignore_ascii_case("d.buaa.edu.cn");
    if is_gateway
        && (mode != crate::domain::ConnectionMode::WebVpn
            || !crate::connection::is_valid_webvpn_gateway(&target))
    {
        return Err(feature_redirect_error(feature));
    }
    if mode == crate::domain::ConnectionMode::WebVpn && !is_gateway {
        crate::connection::to_webvpn_url(target.as_str())
    } else {
        Ok(target.to_string())
    }
}

#[track_caller]
fn feature_redirect_error(feature: &str) -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        format!("{feature} 不支持该重定向"),
    )
    .with_diagnostic("redirect", "redirect_invalid")
}

pub(crate) async fn post_form(
    runtime: &mut ClientRuntime,
    url: String,
    form: &[(&str, String)],
    headers: &[(&str, &str)],
) -> Result<HttpResponse> {
    require_session(runtime)?;
    let body = url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(form.iter().map(|(key, value)| (*key, value.as_str())))
        .finish()
        .into_bytes();
    let mut request = HttpRequest::post(url, body);
    request.headers.insert(
        "Content-Type".into(),
        "application/x-www-form-urlencoded".into(),
    );
    for (name, value) in headers {
        request.headers.insert((*name).into(), (*value).into());
    }
    runtime.request(request).await
}

pub(crate) async fn post_json(
    runtime: &mut ClientRuntime,
    url: String,
    body: Vec<u8>,
    headers: &[(&str, &str)],
) -> Result<HttpResponse> {
    require_session(runtime)?;
    let mut request = HttpRequest::post(url, body);
    request
        .headers
        .insert("Content-Type".into(), "application/json".into());
    for (name, value) in headers {
        request.headers.insert((*name).into(), (*value).into());
    }
    runtime.request(request).await
}

pub(crate) fn body(response: &HttpResponse) -> String {
    String::from_utf8_lossy(&response.body).into_owned()
}

#[track_caller]
pub(crate) fn check_response(response: &HttpResponse, feature: &str) -> Result<()> {
    let text = body(response);
    let direct_final_url = crate::connection::from_webvpn_url(&response.final_url)
        .unwrap_or_else(|_| response.final_url.clone());
    let direct_parsed = url::Url::parse(&direct_final_url).ok();
    let direct_host = direct_parsed
        .as_ref()
        .and_then(|url| url.host_str().map(str::to_ascii_lowercase));
    let sso_final_url = direct_host.as_deref() == Some("sso.buaa.edu.cn");
    let webvpn_gateway_landing = direct_host.as_deref() == Some("d.buaa.edu.cn")
        || (url::Url::parse(&response.final_url)
            .ok()
            .and_then(|url| url.host_str().map(str::to_ascii_lowercase))
            .as_deref()
            == Some("d.buaa.edu.cn")
            && crate::connection::from_webvpn_url(&response.final_url).is_err());
    if response.status == 401
        || sso_final_url
        || webvpn_gateway_landing
        || text.contains("input name=\"execution\"")
        || text.contains("统一身份认证")
    {
        return Err(UbaaError::new(
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            false,
            format!("{feature} 需要认证"),
        )
        .with_diagnostic("response", "authentication_required")
        .with_response(&response.body, Some(response.status)));
    }
    if response.status != 200 {
        return Err(http_status_error(response, feature));
    }
    Ok(())
}

/// 按 HTTP 语义分类；调用方先处理各业务的成功状态和有证据的认证标记。
#[track_caller]
pub(crate) fn http_status_error(response: &HttpResponse, feature: &str) -> UbaaError {
    classify_http_status(response.status, feature)
        .with_response(&response.body, Some(response.status))
}

#[track_caller]
pub(crate) fn classify_http_status(status: u16, feature: &str) -> UbaaError {
    let (code, kind, retryable, reason, message) = match status {
        401 => (
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            false,
            "authentication_required",
            "需要认证",
        ),
        403 => (
            ErrorCode::PermissionDenied,
            ErrorKind::Upstream,
            false,
            "http_forbidden",
            "服务器拒绝访问",
        ),
        408 => (
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "http_request_timeout",
            "上游请求超时",
        ),
        429 => (
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "http_rate_limited",
            "请求过于频繁，请稍后重试",
        ),
        500..=599 => (
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "http_server_error",
            "上游暂时不可用",
        ),
        400..=499 => (
            ErrorCode::BusinessRejected,
            ErrorKind::Upstream,
            false,
            "http_client_error",
            "服务器拒绝请求",
        ),
        _ => (
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "http_status_unexpected",
            "返回了非预期的 HTTP 状态",
        ),
    };
    UbaaError::new(code, kind, retryable, format!("{feature}：{message}"))
        .with_diagnostic("response", reason)
        .with_http_status(status)
}

#[cfg(test)]
mod redirect_tests {
    use super::resolve_feature_redirect;
    use crate::connection::to_webvpn_url;
    use crate::domain::ConnectionMode;

    #[test]
    fn 业务跳转升级sso但不改写业务service或其他主机() {
        let query =
            "service=http%3a%2f%2fbyxt.buaa.edu.cn%2fjwapp%2fsys%2fhomeapp%2findex.do%3fx%3d%2526";
        let target = format!("http://sso.buaa.edu.cn/login?{query}");
        for location in [target.clone(), to_webvpn_url(&target).unwrap()] {
            for mode in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
                let actual = resolve_feature_redirect(
                    "https://byxt.buaa.edu.cn/",
                    &location,
                    mode,
                    "schedule",
                )
                .unwrap();
                let expected = format!("https://sso.buaa.edu.cn/login?{query}");
                assert_eq!(
                    actual,
                    if mode == ConnectionMode::WebVpn {
                        to_webvpn_url(&expected).unwrap()
                    } else {
                        expected
                    }
                );
            }
        }
        let unchanged = "http://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do";
        assert_eq!(
            resolve_feature_redirect(
                "https://byxt.buaa.edu.cn/",
                unchanged,
                ConnectionMode::Direct,
                "schedule"
            )
            .unwrap(),
            unchanged
        );
    }

    #[test]
    fn 业务跳转仍拒绝网关内未登记主机及非http协议() {
        for target in [
            "https://unknown.example.invalid/",
            "ftp://sso.buaa.edu.cn/login",
        ] {
            for location in [target.to_string(), to_webvpn_url(target).unwrap()] {
                for feature in ["schedule", "GSMIS"] {
                    assert!(
                        resolve_feature_redirect(
                            "https://byxt.buaa.edu.cn/",
                            &location,
                            ConnectionMode::WebVpn,
                            feature
                        )
                        .is_err()
                    );
                }
            }
        }
    }
}

#[cfg(test)]
mod error_classification_tests {
    use super::*;

    #[test]
    fn diagnostics_contract_http拒绝限流和服务异常各有明确原因() {
        for (status, code, reason, retryable) in [
            (
                401,
                ErrorCode::AuthenticationRequired,
                "authentication_required",
                false,
            ),
            (403, ErrorCode::PermissionDenied, "http_forbidden", false),
            (
                429,
                ErrorCode::UpstreamUnavailable,
                "http_rate_limited",
                true,
            ),
            (
                503,
                ErrorCode::UpstreamUnavailable,
                "http_server_error",
                true,
            ),
        ] {
            let response = HttpResponse::new(
                status,
                "https://example.invalid/",
                br#"{"code":403,"status":"503","data":"private"}"#.to_vec(),
            );
            let error = check_response(&response, "测试服务").unwrap_err();
            assert_eq!(error.code, code);
            assert_eq!(error.retryable, retryable);
            assert_eq!(error.diagnostic().status, Some(status));
            assert_eq!(error.diagnostic().reason.as_deref(), Some(reason));
            assert_eq!(error.diagnostic().upstream_code, None);
            assert!(!error.diagnostic().to_json().unwrap().contains("private"));
        }
        let gateway = HttpResponse::new(
            200,
            "https://d.buaa.edu.cn/login",
            b"<html><body>Gateway Login</body></html>".to_vec(),
        );
        assert_eq!(
            check_response(&gateway, "测试服务").unwrap_err().code,
            ErrorCode::AuthenticationRequired
        );
    }
}

#[cfg(test)]
mod auth_redirect_tests {
    use super::*;
    use crate::connection::to_webvpn_url;
    use crate::domain::ConnectionMode::WebVpn;
    use crate::facade::testing::FnTransport;
    use crate::session::{EncryptedFileSessionStore, RouteSessionSnapshot, RouteSessions};

    #[test]
    fn 认证跳转拒绝非法外壳且直连解包需要显式允许() {
        use ConnectionMode::Direct;
        let base = "https://app.buaa.edu.cn/";
        let sso = "http://sso.buaa.edu.cn/login?service=http%3A%2F%2Fexample.invalid";
        let wrapped = to_webvpn_url(sso).unwrap();
        assert_eq!(
            resolve_auth_redirect_url(base, &wrapped, Direct, false),
            Err(RedirectReject::InvalidGateway)
        );
        let mut target = resolve_auth_redirect_url(base, &wrapped, Direct, true).unwrap();
        assert_eq!(target.as_str(), sso);
        upgrade_sso_http(&mut target);
        assert_eq!(target.as_str(), sso.replacen("http:", "https:", 1));
        for outer in [
            "http://d.buaa.edu.cn",
            "https://user@d.buaa.edu.cn",
            "https://d.buaa.edu.cn:8443",
            "https://d.buaa.edu.cn.",
        ] {
            let bad = wrapped.replace("https://d.buaa.edu.cn", outer);
            assert_eq!(
                resolve_auth_redirect_url(base, &bad, WebVpn, false),
                Err(RedirectReject::InvalidGateway)
            );
        }
        for raw in [
            "https://d.buaa.edu.cn/login",
            "https://d.buaa.edu.cn/https/bad/",
        ] {
            assert_eq!(
                unwrap_route_target(raw, WebVpn),
                Err(RedirectReject::InvalidWrapper)
            );
        }
    }

    fn redirect(url: &str, status: u16, location: &str) -> HttpResponse {
        let mut response = HttpResponse::new(status, url, vec![]);
        response
            .headers
            .insert("Location".into(), vec![location.into()]);
        response
    }

    fn fixture(
        respond: impl Fn(HttpRequest) -> Result<HttpResponse> + Send + Sync + 'static,
    ) -> (ubaa_test_support::TestTempDir, ClientRuntime) {
        let root = ubaa_test_support::test_temp_dir("primary-auth").unwrap();
        let store = EncryptedFileSessionStore::fixture(&root).unwrap();
        store
            .save_routes(&RouteSessions::new(
                None,
                Some(RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                }),
            ))
            .unwrap();
        let runtime = ClientRuntime::new(WebVpn, FnTransport(respond), store).unwrap();
        (root, runtime)
    }

    #[tokio::test]
    async fn 请求期间会话换代时不处理旧响应或继续发送() {
        use std::sync::{
            Arc,
            atomic::{AtomicBool, Ordering},
        };
        let replaced = Arc::new(AtomicBool::new(false));
        let sent = Arc::clone(&replaced);
        let (_root, mut runtime) = fixture(move |request| {
            assert!(!sent.swap(true, Ordering::SeqCst));
            Ok(redirect(&request.url, 302, "/login"))
        });
        let initial = Url::parse("https://app.buaa.edu.cn/").unwrap();
        let guard = |_: &ClientRuntime| {
            if replaced.load(Ordering::SeqCst) {
                Err(UbaaError::replaced_session())
            } else {
                Ok(())
            }
        };
        for _ in 0..2 {
            let result = follow_auth_redirects::<(), _, _>(
                &mut runtime,
                initial.clone(),
                &[],
                2,
                guard,
                |_, _, _| panic!("旧会话的响应不能进入业务处理"),
            )
            .await;
            assert!(result.unwrap_err().is_replaced_session());
        }
    }

    #[tokio::test]
    async fn 网关和统一认证失效保留来源与状态且业务拒绝不影响主会话() {
        let (_root, mut runtime) = fixture(|request| Ok(redirect(&request.url, 302, "/login")));
        let url = to_webvpn_url("https://app.buaa.edu.cn/").unwrap();
        let sso = to_webvpn_url("https://sso.buaa.edu.cn/login").unwrap();
        let gateway = redirect(&url, 302, "/login");
        let login = HttpResponse::new(401, &sso, vec![]);
        for (error, status, reason) in [
            (
                check_primary_auth(&runtime, &gateway, &url).unwrap_err(),
                302,
                "gateway_session_required",
            ),
            (
                get_with_redirects(&mut runtime, url.clone(), &[], "schedule")
                    .await
                    .unwrap_err(),
                302,
                "gateway_session_required",
            ),
            (
                check_primary_auth(&runtime, &login, &sso).unwrap_err(),
                401,
                "sso_login_required",
            ),
        ] {
            assert_eq!(error.code, ErrorCode::AuthenticationRequired);
            assert!(error.is_main_session_invalidated());
            assert_eq!(error.diagnostic().stage.as_deref(), Some("authentication"));
            assert_eq!(error.diagnostic().reason.as_deref(), Some(reason));
            assert_eq!(error.diagnostic().status, Some(status));
        }
        for response in [
            redirect(&url, 303, "/login"),
            redirect(&url, 302, "/login?service=test"),
            HttpResponse::new(401, &url, vec![]),
            HttpResponse::new(403, &url, vec![]),
        ] {
            check_primary_auth(&runtime, &response, &url).unwrap();
        }
    }
}
