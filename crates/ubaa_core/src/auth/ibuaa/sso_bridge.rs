//! 用原生 OAuth 完成独立的 CAS 登录，沿用所在路线的请求与验票。

use scraper::{Html, Selector};
use url::Url;

use crate::{
    domain::{AuthStatus, ConnectionMode},
    ports::{HttpRequest, HttpResponse},
    runtime::ClientRuntime,
};

use super::super::{AuthWorkflow, is_redirect, upstream_changed};
use super::{
    Credential, IbuaaCoordinator, NativeError, NativeResult, SessionAttempt, SharedAttempt,
    check_scope,
};

const SSO: &str = "sso.buaa.edu.cn";
const APP: &str = "app.buaa.edu.cn";
const OAUTH: &str = "open.weixin.qq.com";
const UC: &str = "uc.buaa.edu.cn";
const LOGIN: &str = "https://sso.buaa.edu.cn/login";
const CLIENT_REDIRECT: &str =
    "https://sso.buaa.edu.cn/clientredirect?client_name=mc-wx&javax.faces.partial.ajax=true";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 (MicroMessenger/6.2) wxwork/3.5.0.4370 wxworklocal/3.5.0.4370 wwlocal/3.5.0.4370 WXWorklocalClientType/Windows WXWorkLocal/3.5.0.4370";

pub(super) async fn bridge(
    runtime: &mut ClientRuntime,
    auth: &mut AuthWorkflow,
    ibuaa: &IbuaaCoordinator,
    credential: Credential<'_>,
    shared: Option<&SharedAttempt>,
    attempt: &SessionAttempt,
) -> NativeResult<AuthStatus> {
    let login = bridge_get(runtime, LOGIN, false, None).await?;
    if login.status != 200 {
        return Err(invalid_redirect());
    }
    let redirect = bridge_get(runtime, CLIENT_REDIRECT, true, Some(&login.final_url)).await?;
    let mut current = redirect_target(runtime, &redirect, &xml_redirect(&redirect)?)?;
    if !is_host(&current, APP) {
        return Err(invalid_redirect());
    }
    let mut authorized = false;
    for _ in 0..16 {
        if is_host(&current, OAUTH) && current.path() == "/connect/oauth2/authorize" && !authorized
        {
            current = ibuaa
                .authorize(runtime, credential, shared, attempt, &current)
                .await?;
            if !is_host(&current, APP) {
                return Err(invalid_redirect());
            }
            authorized = true;
        }
        let response = bridge_get(runtime, current.as_str(), false, None).await?;
        if is_redirect(response.status) {
            let location = response
                .header_first("location")
                .filter(|location| !location.is_empty())
                .ok_or_else(invalid_redirect)?;
            let target = redirect_target(runtime, &response, location)?;
            if is_host(&target, UC) {
                if authorized && is_host(&current, SSO) && current.path() == "/login" {
                    let mut status = auth
                        .validate_status_for(runtime, Some(credential.account()))
                        .await?;
                    status.user = auth.finish_successful_login(runtime, status.user);
                    return Ok(status);
                }
                return Err(invalid_redirect());
            }
            current = target;
        } else if response.status == 200
            && authorized
            && is_host(&current, SSO)
            && current.path() == "/cas/redirect.html"
        {
            let prepared = bridge_get(runtime, LOGIN, true, None).await?;
            if prepared.status != 200 && !is_redirect(prepared.status) {
                return Err(invalid_redirect());
            }
            current.set_path("/login");
        } else {
            return Err(invalid_redirect());
        }
    }
    Err(upstream_changed("i 北航桥接重定向次数超过上限").into())
}

async fn bridge_get(
    runtime: &mut ClientRuntime,
    direct: &str,
    xhr: bool,
    referer: Option<&str>,
) -> NativeResult<HttpResponse> {
    let target = Url::parse(direct).map_err(|_| invalid_redirect())?;
    if !is_host(&target, SSO) && !is_host(&target, APP) {
        return Err(invalid_redirect());
    }
    check_scope(runtime).map_err(NativeError::Stopped)?;
    let expected = runtime.url(direct)?;
    let mut request = HttpRequest::get(&expected).with_header("User-Agent", UA);
    if xhr {
        request = request.with_header("X-Requested-With", "XMLHttpRequest");
    }
    if let Some(referer) = referer {
        request = request.with_header("Referer", referer);
    }
    let response = runtime.request(request).await;
    check_scope(runtime).map_err(NativeError::Stopped)?;
    let response = response?;
    if response.final_url != expected {
        return Err(invalid_redirect());
    }
    Ok(response)
}

fn redirect_target(
    runtime: &ClientRuntime,
    response: &HttpResponse,
    location: &str,
) -> NativeResult<Url> {
    if runtime.mode() == ConnectionMode::WebVpn {
        crate::connection::business_redirect_target(&response.final_url, location)
            .map_err(|_| invalid_redirect())
    } else {
        Url::parse(&response.final_url)
            .and_then(|url| url.join(location))
            .map_err(|_| invalid_redirect())
    }
}

fn is_host(url: &Url, host: &str) -> bool {
    url.scheme() == "https"
        && url.host_str() == Some(host)
        && url.port().is_none()
        && url.username().is_empty()
        && url.password().is_none()
}

fn xml_redirect(response: &HttpResponse) -> NativeResult<String> {
    if response.status != 200 {
        return Err(invalid_redirect());
    }
    let xml = std::str::from_utf8(&response.body).map_err(|_| invalid_redirect())?;
    let fragment = Html::parse_fragment(xml);
    let selector = Selector::parse("redirect").expect("固定跳转元素");
    let mut matches = fragment.select(&selector);
    let value = matches
        .next()
        .and_then(|el| el.value().attr("url"))
        .filter(|url| !url.is_empty())
        .ok_or_else(invalid_redirect)?;
    if matches.next().is_some() {
        return Err(invalid_redirect());
    }
    Ok(value.to_owned())
}

fn invalid_redirect() -> NativeError {
    upstream_changed("i 北航 SSO 桥接跳转无效").into()
}
