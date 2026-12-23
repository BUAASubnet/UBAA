//! 复用当前账号会话与 Direct/WebVPN 软路由读取 `*.buaa.edu.cn` 网页的只读入口。
//!
//! 本入口使用隔离的临时 Cookie 容器（`fork_with_cookie_filter`），不会把抓到的页面
//! Cookie 回写到主业务会话；重定向一旦跳出 `*.buaa.edu.cn`，立刻停止携带校园凭据并
//! 返回 [`CampusWebpageOutcome::ExternalRedirect`] 交由调用方走无 Cookie 公网通道。

use url::Url;

use super::super::types::Operation;
use crate::connection::from_webvpn_url;
use crate::domain::ReadonlyFeature;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::facade::{RoutedError, RoutedResult, UbaaClient};
use crate::ports::{HttpRequest, HttpResponse};
use crate::routing::domains::{OFF_CAMPUS_WEBVPN_DOMAINS, is_direct_only_domain};
use crate::runtime::ClientRuntime;

const MAX_REDIRECTS: usize = 5;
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

/// 判断给定 URL 是否属于北航校园域（含可还原的 `d.buaa.edu.cn` `WebVPN` 链接）。
#[must_use]
pub fn is_campus_webpage_url(raw: &str) -> bool {
    normalize_campus_url(raw).is_ok()
}

fn is_buaa_host(host: &str) -> bool {
    let host = host.to_ascii_lowercase();
    (host == "buaa.edu.cn" || host.ends_with(".buaa.edu.cn")) && host != WEBVPN_HOST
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
    if !is_buaa_host(host) {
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
            if !next.host_str().is_some_and(is_buaa_host) {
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
    /// 复用当前已登录账号的会话与软路由，只读抓取 `*.buaa.edu.cn` 网页（支持还原 `WebVPN` 链接）。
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
    fn accepts_buaa_subdomains_and_decodes_webvpn_urls() {
        assert!(is_campus_webpage_url(
            "https://jiaowu.buaa.edu.cn/info/1.htm"
        ));
        assert!(is_campus_webpage_url("https://buaa.edu.cn/"));
        let wrapped = to_webvpn_url("https://jiaowu.buaa.edu.cn/info/1.htm").unwrap();
        let normalized = normalize_campus_url(&wrapped).unwrap();
        assert_eq!(normalized.as_str(), "https://jiaowu.buaa.edu.cn/info/1.htm");
    }

    #[test]
    fn rejects_non_buaa_hosts_and_sso_logout() {
        assert!(!is_campus_webpage_url("https://example.com/notice"));
        assert!(!is_campus_webpage_url("https://evil-buaa.edu.cn/notice"));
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
        assert!(!next.host_str().is_some_and(is_buaa_host));
    }

    #[test]
    fn webvpn_redirect_to_external_host_decodes_to_external_url() {
        let base = Url::parse("https://jiaowu.buaa.edu.cn/notice/1").unwrap();
        let wire_base = to_webvpn_url(base.as_str()).unwrap();
        let wrapped_target = to_webvpn_url("https://example.org/doc").unwrap();
        let next = resolve_next_url(&wire_base, &base, &wrapped_target).unwrap();
        assert_eq!(next.as_str(), "https://example.org/doc");
        assert!(!next.host_str().is_some_and(is_buaa_host));
    }
}
