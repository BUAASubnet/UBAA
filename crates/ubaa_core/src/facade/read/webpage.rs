//! 复用当前账号会话与 Direct/WebVPN 软路由读取 `*.buaa.edu.cn` 网页的只读入口。
//!
//! 本入口使用隔离的临时 Cookie 容器（`fork_with_cookie_filter`），不会把抓到的页面
//! Cookie 回写到主业务会话；重定向一旦跳出 `*.buaa.edu.cn`，立刻停止携带校园凭据并
//! 返回 [`CampusWebpageOutcome::ExternalRedirect`] 交由调用方走无 Cookie 公网通道。

use scraper::{ElementRef, Html, Selector};
use std::sync::LazyLock;
use url::Url;

use super::super::types::Operation;
use crate::connection::from_webvpn_url;
use crate::domain::ReadonlyFeature;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::facade::{RoutedError, RoutedResult, UbaaClient};
use crate::ports::{HttpRequest, HttpResponse};
use crate::routing::domains::{
    OFF_CAMPUS_WEBVPN_DOMAINS, is_allowed_domain, is_direct_only_domain,
};
use crate::runtime::ClientRuntime;

static META_REFRESH: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse("head meta[http-equiv][content]").unwrap());
static INLINE_SCRIPT: LazyLock<Selector> =
    LazyLock::new(|| Selector::parse("script:not([src])").unwrap());

const MAX_REDIRECTS: usize = 8;
const MAX_CAMPUS_WEBPAGE_BYTES: usize = 4 * 1024 * 1024;
const WEBVPN_HOST: &str = "d.buaa.edu.cn";
const SSO_HOST: &str = "sso.buaa.edu.cn";

/// 校园网页只读抓取结果。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum CampusWebpageOutcome {
    /// 成功在 `*.buaa.edu.cn` 域内取得响应。
    Page {
        /// 还原后的校内逻辑 URL（不含 `WebVPN` 包装）。
        final_url: String,
        /// HTTP 状态码。
        status: u16,
        /// 原始 `Content-Type` 响应头（若存在）。
        content_type: Option<String>,
        /// 响应正文原始字节（已限制最大体积）。
        body: Vec<u8>,
    },
    /// 重定向跳出了 `*.buaa.edu.cn`，已切断校园登录态，应改走公网无 Cookie 通道。
    ExternalRedirect {
        /// 跳转目标 URL。
        url: String,
    },
}

/// 判断给定 URL 是否属于北航校园域（含可还原的 `d.buaa.edu.cn` `WebVPN` 链接与已知校内业务 IP）。
#[must_use]
pub fn is_campus_webpage_url(raw: &str) -> bool {
    normalize_campus_url(raw).is_ok()
}

fn is_campus_host(host: &str) -> bool {
    let host = host.trim_matches(['[', ']']).to_ascii_lowercase();
    if matches!(host.as_str(), WEBVPN_HOST | "mail.buaa.edu.cn") {
        return false;
    }
    host == "buaa.edu.cn"
        || host.ends_with(".buaa.edu.cn")
        || is_allowed_domain(&host)
        || is_direct_only_domain(&host)
}

fn is_sso_logout(url: &Url) -> bool {
    url.host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(SSO_HOST))
        && url
            .path()
            .trim_end_matches('/')
            .eq_ignore_ascii_case("/logout")
}

fn normalize_campus_url(raw: &str) -> Result<Url> {
    let trimmed = raw.trim();
    let parsed = Url::parse(trimmed).map_err(|_| UbaaError::invalid_input("链接格式无效"))?;
    if !matches!(parsed.scheme(), "http" | "https")
        || !parsed.username().is_empty()
        || parsed.password().is_some()
    {
        return Err(UbaaError::invalid_input("仅支持标准 HTTP/HTTPS 链接"));
    }
    let logical = if parsed
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        let decoded = from_webvpn_url(parsed.as_str())
            .map_err(|_| UbaaError::invalid_input("无法还原该 WebVPN 链接"))?;
        Url::parse(&decoded).map_err(|_| UbaaError::invalid_input("还原后的链接格式无效"))?
    } else {
        parsed
    };
    let host = logical
        .host_str()
        .ok_or_else(|| UbaaError::invalid_input("链接缺少主机名"))?;
    if !is_campus_host(host) {
        return Err(UbaaError::invalid_input("该链接不属于北航校园域"));
    }
    if is_sso_logout(&logical) {
        return Err(UbaaError::invalid_input("不允许访问统一认证登出链接"));
    }
    Ok(logical)
}

fn header_first(response: &HttpResponse, name: &str) -> Option<String> {
    response
        .headers
        .iter()
        .find(|(key, _)| key.eq_ignore_ascii_case(name))
        .and_then(|(_, values)| values.first())
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
}

/// 从静态 HTML 响应中提取安全可跟随的客户端跳转目标（`<meta http-equiv="refresh">` 或极简无条件 `<script>` 跳转）。
#[must_use]
pub fn extract_html_redirect_url(body: &[u8], content_type: Option<&str>) -> Option<String> {
    if !looks_like_html_response(body, content_type) {
        return None;
    }
    let head_slice = &body[..body.len().min(8192)];
    let text = String::from_utf8_lossy(head_slice);
    let document = Html::parse_document(&text);
    for tag in document.select(&META_REFRESH) {
        if tag
            .attr("http-equiv")?
            .trim()
            .eq_ignore_ascii_case("refresh")
            && let Some(target) = parse_refresh_content(tag.attr("content")?)
        {
            return Some(target);
        }
    }

    if body.len() > 4096 {
        return None;
    }
    let visible = document.root_element().descendants().filter_map(|node| {
        let text = node.value().as_text()?;
        let hidden = node
            .ancestors()
            .filter_map(ElementRef::wrap)
            .any(|ancestor| {
                matches!(
                    ancestor.value().name(),
                    "script" | "style" | "title" | "noscript"
                )
            });
        (!hidden).then_some(text.chars())
    });
    if visible
        .flatten()
        .filter(|ch| !ch.is_whitespace())
        .take(40)
        .count()
        == 40
    {
        return None;
    }

    let mut targets = document
        .select(&INLINE_SCRIPT)
        .filter_map(|tag| parse_simple_location_script(&tag.text().collect::<String>()));
    let target = targets.next()?;
    targets.next().is_none().then_some(target)
}

fn looks_like_html_response(body: &[u8], content_type: Option<&str>) -> bool {
    if let Some(ct) = content_type {
        let mime = ct
            .split(';')
            .next()
            .unwrap_or_default()
            .trim()
            .to_ascii_lowercase();
        if !mime.is_empty() && mime != "text/html" && mime != "application/xhtml+xml" {
            return false;
        }
    }
    let prefix = String::from_utf8_lossy(&body[..body.len().min(512)]).to_ascii_lowercase();
    prefix.contains("<!doctype html")
        || prefix.contains("<html")
        || prefix.contains("<head")
        || prefix.contains("<meta")
        || prefix.contains("<script")
        || prefix.contains("<body")
}

fn parse_refresh_content(content: &str) -> Option<String> {
    let trimmed = content.trim();
    let num_end = trimmed
        .find(|ch: char| !ch.is_ascii_digit() && ch != '.')
        .unwrap_or(trimmed.len());
    if num_end == 0 {
        return None;
    }
    let delay: f64 = trimmed[..num_end].parse().ok()?;
    if !delay.is_finite() || !(0.0..=5.0).contains(&delay) {
        return None;
    }
    let rest = trimmed[num_end..].trim_start();
    let rest = rest
        .strip_prefix(';')
        .or_else(|| rest.strip_prefix(','))?
        .trim_start();
    if rest.len() < 4 || !rest.as_bytes()[..3].eq_ignore_ascii_case(b"url") {
        return None;
    }
    let after_url = rest[3..].trim_start().strip_prefix('=')?.trim();
    let unquoted = after_url
        .strip_prefix('"')
        .and_then(|v| v.strip_suffix('"'))
        .or_else(|| {
            after_url
                .strip_prefix('\'')
                .and_then(|v| v.strip_suffix('\''))
        })
        .unwrap_or(after_url)
        .trim();
    clean_redirect_literal(unquoted)
}

fn clean_redirect_literal(raw: &str) -> Option<String> {
    let target = raw.trim();
    (!target.is_empty() && !target.chars().any(char::is_control)).then(|| target.to_owned())
}

fn parse_simple_location_script(script: &str) -> Option<String> {
    let stripped = strip_js_comments(script);
    let compact = stripped.trim();
    if compact.is_empty() || compact.len() > 512 {
        return None;
    }
    let lower = compact.to_ascii_lowercase();
    for forbidden in [
        "if(", "if ", "else", "for(", "for ", "while(", "while ", "switch", "try", "catch",
        "function", "=>",
    ] {
        if lower.contains(forbidden) {
            return None;
        }
    }
    for prefix in [
        "window.location.href",
        "top.location.href",
        "self.location.href",
        "document.location.href",
        "location.href",
        "window.location.replace",
        "top.location.replace",
        "self.location.replace",
        "location.replace",
        "window.location.assign",
        "location.assign",
        "window.location",
        "top.location",
        "self.location",
        "document.location",
        "location",
    ] {
        if let Some(pos) = lower.find(prefix) {
            let after = compact[pos + prefix.len()..].trim_start();
            let rhs = if prefix.ends_with("replace") || prefix.ends_with("assign") {
                after.strip_prefix('(')?.trim_start()
            } else {
                after.strip_prefix('=')?.trim_start()
            };
            let quote = rhs.chars().next().filter(|ch| matches!(ch, '"' | '\''))?;
            let after_quote = &rhs[1..];
            let end_quote = after_quote.find(quote)?;
            let tail = after_quote[end_quote + 1..].trim_start();
            if tail.starts_with('+') {
                return None;
            }
            // script 是原始文本，跳转字面量中的 HTML 实体需要单独解码。
            let literal = &after_quote[..end_quote];
            if literal.contains("&amp;") {
                return clean_redirect_literal(&literal.replace("&amp;", "&"));
            }
            return clean_redirect_literal(literal);
        }
    }
    None
}

fn strip_js_comments(script: &str) -> String {
    let mut out = String::with_capacity(script.len());
    for line in script.lines() {
        let trimmed = line.trim();
        if trimmed.starts_with("//") {
            continue;
        }
        out.push_str(trimmed);
        out.push('\n');
    }
    while let Some(start) = out.find("/*") {
        if let Some(end) = out[start + 2..].find("*/") {
            out.replace_range(start..start + 2 + end + 2, "");
        } else {
            out.truncate(start);
            break;
        }
    }
    out
}

fn resolve_next_url(wire_base: &str, logical_base: &Url, location: &str) -> Result<Url> {
    let base = Url::parse(wire_base).unwrap_or_else(|_| logical_base.clone());
    let joined = base
        .join(location)
        .map_err(|_| UbaaError::invalid_input("重定向目标链接无效"))?;
    if joined
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case(WEBVPN_HOST))
    {
        if let Ok(decoded) = from_webvpn_url(joined.as_str())
            && let Ok(parsed) = Url::parse(&decoded)
        {
            return Ok(parsed);
        }
        return Err(UbaaError::new(
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            true,
            "校园 WebVPN 会话已失效，请重新登录",
        ));
    }
    Ok(joined)
}

fn resolve_html_redirect_url(wire_base: &str, logical_base: &Url, target: &str) -> Result<Url> {
    let trimmed = target.trim();
    let lower = trimmed.to_ascii_lowercase();
    if lower.starts_with("http://")
        || lower.starts_with("https://")
        || lower.starts_with("//")
        || lower.starts_with("/http/")
        || lower.starts_with("/https/")
        || lower.starts_with("/http-")
        || lower.starts_with("/https-")
    {
        return resolve_next_url(wire_base, logical_base, trimmed);
    }
    logical_base
        .join(trimmed)
        .map_err(|_| UbaaError::invalid_input("重定向目标链接无效"))
}

async fn fetch_in_isolated_runtime(
    runtime: &mut ClientRuntime,
    initial: Url,
) -> Result<CampusWebpageOutcome> {
    let mut current = initial;
    for _ in 0..=MAX_REDIRECTS {
        if is_sso_logout(&current) {
            return Err(UbaaError::invalid_input("不允许重定向至统一认证登出链接"));
        }
        let wire_url = runtime.url(current.as_str())?;
        let response = runtime.request(HttpRequest::get(wire_url.clone())).await?;
        if matches!(response.status, 301 | 302 | 303 | 307 | 308)
            && let Some(location) = header_first(&response, "location")
        {
            let next = resolve_next_url(&wire_url, &current, &location)?;
            if !matches!(next.scheme(), "http" | "https")
                || !next.username().is_empty()
                || next.password().is_some()
            {
                return Err(UbaaError::invalid_input("重定向到不支持的链接协议"));
            }
            if !next.host_str().is_some_and(is_campus_host) {
                return Ok(CampusWebpageOutcome::ExternalRedirect { url: next.into() });
            }
            current = next;
            continue;
        }
        if response.body.len() > MAX_CAMPUS_WEBPAGE_BYTES {
            return Err(UbaaError::new(
                ErrorCode::BusinessUnavailable,
                ErrorKind::Upstream,
                false,
                "校园页面体积过大，超出读取上限",
            ));
        }
        let content_type = header_first(&response, "content-type");
        if (200..300).contains(&response.status)
            && response.status != 204
            && let Some(target) = extract_html_redirect_url(&response.body, content_type.as_deref())
            && let Ok(next) = resolve_html_redirect_url(&wire_url, &current, &target)
            && matches!(next.scheme(), "http" | "https")
            && next.username().is_empty()
            && next.password().is_none()
            && next != current
        {
            if !next.host_str().is_some_and(is_campus_host) {
                return Ok(CampusWebpageOutcome::ExternalRedirect { url: next.into() });
            }
            current = next;
            continue;
        }
        return Ok(CampusWebpageOutcome::Page {
            final_url: current.into(),
            status: response.status,
            content_type,
            body: response.body,
        });
    }
    Err(UbaaError::new(
        ErrorCode::BusinessUnavailable,
        ErrorKind::Upstream,
        false,
        "校园页面重定向次数过多",
    ))
}

impl UbaaClient {
    /// 复用当前已登录账号的会话与软路由，只读抓取北航校园域与已知校内业务主机网页（支持还原 `WebVPN` 链接）。
    ///
    /// # Errors
    /// URL 不合法或不属于北航校园域、账号/会话失效、网络错误或超过重定向/体积上限时返回错误。
    pub async fn fetch_campus_webpage(&self, url: &str) -> RoutedResult<CampusWebpageOutcome> {
        let logical = normalize_campus_url(url).map_err(RoutedError::unresolved)?;
        let host = logical.host_str().unwrap_or_default().to_ascii_lowercase();
        let operation = if OFF_CAMPUS_WEBVPN_DOMAINS
            .iter()
            .any(|candidate| candidate.eq_ignore_ascii_case(&host))
        {
            Operation::User
        } else {
            Operation::Feature(ReadonlyFeature::Portal)
        };
        let allow_fallback = !is_direct_only_domain(&host);
        let route = self.resolve_operation(operation).await?;
        let (route, result) = crate::facade::routing::read_with_fallback!(
            self,
            route,
            |res: &Result<CampusWebpageOutcome>| res.is_ok(),
            allow_fallback,
            {
                let mut isolated = self
                    .runtime_for(route.mode)
                    .fork_with_cookie_filter(|_| true);
                fetch_in_isolated_runtime(&mut isolated, logical.clone()).await
            }
        );
        self.finish_routed(route, result)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::connection::to_webvpn_url;

    #[test]
    fn mail_网页不携带学校登录态() {
        assert!(!is_campus_webpage_url("https://mail.buaa.edu.cn/"));
    }

    #[test]
    fn accepts_buaa_subdomains_known_campus_ips_and_decodes_webvpn_urls() {
        assert!(is_campus_webpage_url(
            "https://jiaowu.buaa.edu.cn/info/1.htm"
        ));
        assert!(is_campus_webpage_url("https://buaa.edu.cn/"));
        assert!(is_campus_webpage_url("http://10.212.28.38/"));
        assert!(is_campus_webpage_url("http://10.212.28.38/main.php"));
        assert!(is_campus_webpage_url("http://10.60.0.100/"));
        assert!(is_campus_webpage_url("http://221.12.169.12:18080/"));
        let wrapped = to_webvpn_url("https://jiaowu.buaa.edu.cn/info/1.htm").unwrap();
        let normalized = normalize_campus_url(&wrapped).unwrap();
        assert_eq!(normalized.as_str(), "https://jiaowu.buaa.edu.cn/info/1.htm");
        let wrapped_ip = to_webvpn_url("http://10.212.28.38/main.php").unwrap();
        let normalized_ip = normalize_campus_url(&wrapped_ip).unwrap();
        assert_eq!(normalized_ip.as_str(), "http://10.212.28.38/main.php");
    }

    #[test]
    fn rejects_non_buaa_hosts_unknown_private_ips_and_sso_logout() {
        assert!(!is_campus_webpage_url("https://example.com/notice"));
        assert!(!is_campus_webpage_url("https://evil-buaa.edu.cn/notice"));
        assert!(!is_campus_webpage_url("http://127.0.0.1/"));
        assert!(!is_campus_webpage_url("http://10.0.0.1/"));
        assert!(!is_campus_webpage_url("http://192.168.1.1/"));
        assert!(!is_campus_webpage_url("https://sso.buaa.edu.cn/logout"));
        assert!(!is_campus_webpage_url(
            "https://sso.buaa.edu.cn/logout?service=x"
        ));
    }

    #[test]
    fn external_redirect_is_detected_without_re_entering_buaa_scope() {
        let base = Url::parse("https://jiaowu.buaa.edu.cn/notice/1").unwrap();
        let next =
            resolve_next_url(base.as_str(), &base, "https://mp.weixin.qq.com/s/abc").unwrap();
        assert!(!next.host_str().is_some_and(is_campus_host));
    }

    #[test]
    fn webvpn_redirect_to_external_host_decodes_to_external_url() {
        let base = Url::parse("https://jiaowu.buaa.edu.cn/notice/1").unwrap();
        let wire_base = to_webvpn_url(base.as_str()).unwrap();
        let wrapped_target = to_webvpn_url("https://example.org/doc").unwrap();
        let next = resolve_next_url(&wire_base, &base, &wrapped_target).unwrap();
        assert_eq!(next.as_str(), "https://example.org/doc");
        assert!(!next.host_str().is_some_and(is_campus_host));
    }

    #[test]
    fn extracts_meta_refresh_and_ignores_long_delay_or_comments() {
        let html = br#"<!doctype html><html><head>
            <!-- <meta http-equiv="refresh" content="0;url=/commented"> -->
            <meta http-equiv=refresh content="0; URL='/portal/home?a=1&amp;b=2'">
        </head><body></body></html>"#;
        assert_eq!(
            extract_html_redirect_url(html, Some("text/html")).as_deref(),
            Some("/portal/home?a=1&b=2")
        );

        let long_delay =
            br#"<html><head><meta http-equiv="refresh" content="60;url=/later"></head></html>"#;
        assert_eq!(
            extract_html_redirect_url(long_delay, Some("text/html")),
            None
        );

        let self_refresh = br#"<html><head><meta http-equiv="refresh" content="5"></head></html>"#;
        assert_eq!(
            extract_html_redirect_url(self_refresh, Some("text/html")),
            None
        );
    }

    #[test]
    fn extracts_simple_unconditional_script_redirect_but_ignores_conditional_or_spa() {
        let jsp = br#"<html><body>Welcome!<script>window.location.href="/ve/back/coursePlatform/course.shtml?method=index&amp;x=1";</script></body></html>"#;
        assert_eq!(
            extract_html_redirect_url(jsp, Some("text/html")).as_deref(),
            Some("/ve/back/coursePlatform/course.shtml?method=index&x=1")
        );

        let conditional =
            br#"<html><body><script>if (!ok) { location.href = "/login"; }</script></body></html>"#;
        assert_eq!(
            extract_html_redirect_url(conditional, Some("text/html")),
            None
        );

        let uc_spa = br"<!DOCTYPE html><html><head><title></title><script>function readTextFile(f, cb){ if(true){ cb(); } }</script></head><body><div id=app></div><script src=/static/js/app.js></script></body></html>";
        assert_eq!(extract_html_redirect_url(uc_spa, Some("text/html")), None);
    }

    #[test]
    fn 脚本跳转仅接受短页面中唯一的内联目标() {
        let page = |count| {
            format!(
                r#"<html><title>{}</title><body>{}<script src = "app.js">location='/ignored'</script>
            <script>location='/next'</script></body></html>"#,
                "标题".repeat(30),
                "文".repeat(count)
            )
        };
        assert_eq!(
            extract_html_redirect_url(page(39).as_bytes(), None).as_deref(),
            Some("/next")
        );
        assert_eq!(extract_html_redirect_url(page(40).as_bytes(), None), None);
        let multiple = b"<script>location='/a'</script><script>location='/b'</script>";
        assert_eq!(extract_html_redirect_url(multiple, None), None);
    }

    #[test]
    fn html_redirect_resolves_relative_paths_under_webvpn_without_breaking() {
        let logical = Url::parse("https://iclass.buaa.edu.cn:8188/ve/").unwrap();
        let wire = to_webvpn_url(logical.as_str()).unwrap();
        let next =
            resolve_html_redirect_url(&wire, &logical, "/ve/back/coursePlatform/course.shtml")
                .unwrap();
        assert_eq!(
            next.as_str(),
            "https://iclass.buaa.edu.cn:8188/ve/back/coursePlatform/course.shtml"
        );
    }
}
