//! 严格限制主机和路径的业务 CAS 认证。
use super::parser::invalid;
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::features::http::{
    self,
    AuthRedirectStep::{Continue, Done},
};
use crate::runtime::ClientRuntime;

pub(super) fn check_generation(runtime: &ClientRuntime, generation: u64) -> Result<()> {
    crate::features::require_session(runtime)?;
    if runtime.feature_state().ihome.snapshot().0 != generation {
        return Err(auth_error());
    }
    Ok(())
}
#[track_caller]
fn auth_error() -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamUnavailable,
        ErrorKind::Upstream,
        false,
        "无法复用 iHome 登录，请重新登录后重试",
    )
}
pub(super) fn callback(raw: &str) -> Result<(url::Url, Option<String>)> {
    let mut url = http::unwrap_route_target(raw, ConnectionMode::WebVpn).map_err(|_| invalid())?;
    if !crate::connection::is_valid_auth_target(
        &url,
        &["sso.buaa.edu.cn", "i.buaa.edu.cn"],
        false,
        &[],
    ) {
        return Err(auth_error());
    }
    let token = if url.host_str() == Some("i.buaa.edu.cn") && url.path() == "/web/" {
        let fragment = url.fragment().unwrap_or_default();
        let params: Vec<_> =
            url::form_urlencoded::parse(fragment.split_once('?').map_or("", |(_, q)| q).as_bytes())
                .collect();
        if fragment.starts_with("/login?") && params.iter().any(|(k, v)| k == "type" && v == "0") {
            params
                .iter()
                .find(|(k, v)| k == "token" && !v.trim().is_empty())
                .map(|(_, v)| v.to_string())
        } else {
            None
        }
    } else {
        None
    };
    http::upgrade_sso_http(&mut url);
    if url.scheme() == "http" {
        url.set_scheme("https").map_err(|()| invalid())?;
    }
    url.set_fragment(None);
    Ok((url, token))
}
pub(super) async fn ensure_token(runtime: &mut ClientRuntime) -> Result<String> {
    crate::features::require_session(runtime)?;
    let state = runtime.feature_state();
    let _guard = state.ihome.login_guard().await;
    let (generation, cached) = state.ihome.snapshot();
    if let Some(token) = cached {
        return Ok(token);
    }
    let initial = url::Url::parse(
        "https://sso.buaa.edu.cn/login?service=http%3A%2F%2Fi.buaa.edu.cn%2Fapi%2FauthLogin",
    )
    .map_err(|_| invalid())?;
    let mode = runtime.mode();
    let token = http::follow_auth_redirects(
        runtime,
        initial,
        &[],
        12,
        |r| check_generation(r, generation),
        |_, expected, response| {
            if response.final_url != expected || !http::is_redirect_status(response.status) {
                return Err(auth_error());
            }
            let target =
                http::response_redirect_url(response, mode, false).map_err(|_| auth_error())?;
            let (url, token) = callback(target.as_str())?;
            Ok(token.map_or(Continue(url), Done))
        },
    )
    .await?
    .ok_or_else(auth_error)?;
    if !state.ihome.store(generation, token.clone()) {
        return Err(auth_error());
    }
    Ok(token)
}
