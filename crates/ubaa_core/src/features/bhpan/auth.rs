use super::{
    parse,
    wire::{self, ORIGIN},
};
use crate::domain::{ConnectionMode, SecretValue};
use crate::error::{ErrorCode, Result, UbaaError};
use crate::features::http;
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;
use url::Url;

const LOGIN: &str =
    "https://bhpan.buaa.edu.cn/anyshare/oauth2/login?redirect=%2Fanyshare%2Fzh-cn%2Fportal";
const CALLBACK: &str = "/anyshare/oauth2/login/callback";
const SSO: &str =
    "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbhpan.buaa.edu.cn%2Foauth2%2Fsignin";
const REFRESH_TOKEN: &str = "client.oauth2_refresh_token";
const REFRESH: &str = "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/refreshToken?isforced=false";
const OAUTH_TOKEN: &str = "client.oauth2_token";

pub(crate) fn cached_oauth_token(runtime: &ClientRuntime) -> Result<Option<SecretValue>> {
    let now = runtime.now();
    let token = runtime.with_jar_write(|jar| jar.cookie_value_for_url(OAUTH_TOKEN, ORIGIN, now))?;
    Ok(token
        .filter(|value| !value.is_empty())
        .map(SecretValue::new))
}

pub(crate) fn clear_oauth_token_if_matches(
    runtime: &mut ClientRuntime,
    token: &SecretValue,
) -> Result<bool> {
    let removed = runtime.clear_cookie_if_matches(OAUTH_TOKEN, ORIGIN, token.expose_secret())?;
    if removed && runtime.has_local_session() {
        runtime.refresh_authentication(&mut || {})?;
    }
    Ok(removed)
}

pub(crate) fn is_oauth_token_cookie(cookie: &crate::session::StoredCookie) -> bool {
    const HOST: &str = "bhpan.buaa.edu.cn";
    matches!(cookie.name.as_str(), OAUTH_TOKEN | REFRESH_TOKEN)
        && (cookie.domain.eq_ignore_ascii_case(HOST)
            || (!cookie.host_only
                && HOST.ends_with(&format!(".{}", cookie.domain.to_ascii_lowercase()))))
}

pub(crate) fn clear_all_oauth_token_cookies(runtime: &mut ClientRuntime) -> Result<bool> {
    let removed = runtime.with_jar_write(|jar| {
        let before = jar.cookies().len();
        jar.retain(|cookie| !is_oauth_token_cookie(cookie));
        jar.cookies().len() != before
    });
    if removed && runtime.has_local_session() {
        runtime.refresh_authentication(&mut || {})?;
    }
    Ok(removed)
}

pub(crate) async fn login(runtime: &mut ClientRuntime) -> Result<SecretValue> {
    if runtime.mode() != ConnectionMode::Direct {
        return Err(unavailable());
    }
    let result = login_inner(runtime).await;
    runtime.set_scoped_cookie("login_challenge=; Path=/; Secure; Max-Age=0", ORIGIN)?;
    result
}
async fn login_inner(runtime: &mut ClientRuntime) -> Result<SecretValue> {
    if runtime
        .cookie_value(REFRESH_TOKEN, REFRESH)?
        .is_some_and(|v| !v.is_empty())
    {
        let response = runtime
            .request_with_pre_send_check(
                HttpRequest::get(REFRESH),
                ClientRuntime::ensure_session_revision,
            )
            .await?;
        runtime.ensure_session_revision()?;
        if response.final_url != REFRESH {
            return Err(parse::invalid());
        }
        if (200..=299).contains(&response.status)
            && let Some(token) = cached_oauth_token(runtime)?
        {
            runtime.refresh_authentication(&mut || {})?;
            return Ok(token);
        }
        clear_all_oauth_token_cookies(runtime)?;
    }
    let landing = navigate(runtime, LOGIN, true).await?;
    if landing.path() == "/oauth2/signin" {
        let raw = landing.query().ok_or_else(|| parse::invalid())?;
        let mut values = raw
            .split('&')
            .filter_map(|p| p.strip_prefix("login_challenge="));
        let value = values
            .next()
            .filter(|v| !v.is_empty())
            .ok_or_else(|| parse::invalid())?;
        if values.next().is_some() || value.contains([';', '\r', '\n']) {
            return Err(parse::invalid());
        }
        runtime.set_scoped_cookie(&format!("login_challenge={value}; Path=/; Secure"), ORIGIN)?;
        let callback = navigate(runtime, SSO, false).await?;
        if callback.path() != CALLBACK {
            return Err(parse::invalid());
        }
    } else if landing.path() == CALLBACK {
        if cached_oauth_token(runtime)?.is_none() {
            let final_url = navigate(runtime, REFRESH, false).await?;
            if final_url.path() != "/anyshare/oauth2/login/refreshToken"
                && final_url.path() != CALLBACK
            {
                return Err(parse::invalid());
            }
        }
    } else {
        return Err(parse::invalid());
    }
    let token = cached_oauth_token(runtime)?.ok_or_else(|| {
        UbaaError::new(
            crate::error::ErrorCode::PermissionDenied,
            crate::error::ErrorKind::Authentication,
            false,
            "云盘回调未取得有效授权，请恢复学校登录后重新打开",
        )
    })?;
    runtime.refresh_authentication(&mut || {})?;
    Ok(token)
}

async fn navigate(runtime: &mut ClientRuntime, start: &str, stop_signin: bool) -> Result<Url> {
    let mut current = checked(start)?;
    for _ in 0..20 {
        let response = runtime
            .request_with_pre_send_check(
                HttpRequest::get(current.as_str()),
                ClientRuntime::ensure_session_revision,
            )
            .await?;
        runtime.ensure_session_revision()?;
        if response.final_url != current.as_str() {
            return Err(parse::invalid());
        }
        http::check_primary_auth(runtime, &response, current.as_str())?;
        if (200..=299).contains(&response.status) {
            if current.host_str() == Some("sso.buaa.edu.cn") {
                return Err(UbaaError::authentication_required(
                    "学校 SSO 会话需要恢复，请重新登录后打开云盘",
                ));
            }
            return Ok(current);
        }
        if !http::is_redirect_status(response.status) {
            wire::status(&response, false)?;
            return Err(parse::invalid());
        }
        // callback 本身需要执行，之后的 portal 跳转不属于认证请求。
        if current.path() == CALLBACK || (stop_signin && current.path() == "/oauth2/signin") {
            return Ok(current);
        }
        let next = current
            .join(
                response
                    .header_first("location")
                    .ok_or_else(|| parse::invalid())?,
            )
            .map_err(|_| parse::invalid())?;
        current = checked(next.as_str())?;
    }
    Err(UbaaError::upstream_changed("云盘认证跳转次数超过上限"))
}
pub(crate) fn requires_main_session(error: &UbaaError) -> bool {
    (error.code == ErrorCode::AuthenticationRequired && !error.is_business_authentication())
        || error.diagnostic().reason.as_deref() == Some("bearer_session_required")
}

pub(crate) fn checked(raw: &str) -> Result<Url> {
    let mut u = Url::parse(raw).map_err(|_| parse::invalid())?;
    // 代理例外按主机匹配。所有跳转都使用不带 HTTPS 默认端口的地址。
    if u.scheme() == "https" && u.port_or_known_default() == Some(443) {
        u.set_port(None).map_err(|()| parse::invalid())?;
    }
    if !crate::connection::is_valid_auth_target(
        &u,
        &["bhpan.buaa.edu.cn", "sso.buaa.edu.cn"],
        true,
        &[],
    ) || u.fragment().is_some()
    {
        return Err(parse::invalid());
    }
    let valid = match u.host_str() {
        Some("bhpan.buaa.edu.cn") => matches!(
            u.path(),
            "/anyshare/oauth2/login"
                | "/oauth2/signin"
                | "/oauth2/auth"
                | "/oauth2/consent"
                | CALLBACK
                | "/anyshare/oauth2/login/refreshToken"
        ),
        Some("sso.buaa.edu.cn") if u.path() == "/login" => {
            let q: Vec<_> = u.query_pairs().collect();
            q.len() == 1
                && q[0].0 == "service"
                && q[0].1 == "https://bhpan.buaa.edu.cn/oauth2/signin"
        }
        _ => false,
    };
    if valid { Ok(u) } else { Err(parse::invalid()) }
}
#[track_caller]
pub(crate) fn unavailable() -> UbaaError {
    UbaaError::bhpan_route_unverified()
}
