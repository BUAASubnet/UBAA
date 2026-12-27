//! 阳光打卡 OAuth 跳转、业务登录与路线内凭据。

use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::features::http::{
    self,
    AuthRedirectStep::{Continue, Done},
    RedirectReject,
};
use crate::ports::HttpRequest;
use crate::runtime::ClientRuntime;

use super::YgdkCredential;
use super::http::ensure_active_generation;
use super::parser::{error, integer, parse_envelope, string};

const OAUTH_URL: &str = "https://app.buaa.edu.cn/uc/api/oauth/index?redirect=https%3A%2F%2Fygdk.buaa.edu.cn%2F%23%2Fhome&appid=200230221144501510&state=STATE&qrcode=1";
const LOGIN_URL: &str = "https://ygdk.buaa.edu.cn/api/Front/Clockin/User/campusAppLogin";
const REDIRECT_LIMIT: usize = 10;

pub(super) async fn ensure_login(runtime: &mut ClientRuntime) -> Result<YgdkCredential> {
    super::super::require_session(runtime)?;
    let state = runtime.feature_state();
    let cached_ygdk = |now: std::time::SystemTime| {
        crate::runtime::now_seconds_at(now).ok().map_or_else(
            || state.ygdk.credential(),
            |ts| state.ygdk.credential_at(ts),
        )
    };
    if let Some(value) = cached_ygdk(runtime.now()) {
        return Ok(value);
    }
    let _guard = state.ygdk.login_guard().await;
    if let Some(value) = cached_ygdk(runtime.now()) {
        return Ok(value);
    }
    let generation = state.ygdk.generation();
    let code = oauth_code(runtime, generation).await?;
    let mut url =
        url::Url::parse(&runtime.url(LOGIN_URL)?).map_err(|_| error("阳光打卡登录地址无效"))?;
    url.query_pairs_mut().append_pair("code", &code);
    let expected_final_url = url.to_string();
    let response = runtime
        .request_with_pre_send_check(HttpRequest::get(expected_final_url.clone()), |runtime| {
            ensure_active_generation(runtime, generation)
        })
        .await?;
    ensure_active_generation(runtime, generation)?;
    crate::features::http::check_primary_auth(runtime, &response, &expected_final_url)?;
    if response.status != 200 || response.final_url != expected_final_url {
        return Err(error("阳光打卡登录失败"));
    }
    let value = parse_envelope(&super::super::body(&response))?;
    let data = value
        .get("data")
        .unwrap_or(&value)
        .as_object()
        .ok_or_else(|| error("阳光打卡登录响应无效"))?;
    let uid = integer(data, "uid").ok_or_else(|| error("阳光打卡返回 uid 缺失"))?;
    let token = string(data, "token").ok_or_else(|| error("阳光打卡返回 token 缺失"))?;
    let credential = YgdkCredential {
        uid,
        token: percent_decode(&token),
    };
    let stored = match (
        crate::runtime::now_seconds_at(runtime.now()).ok(),
        crate::session::business_cache::BusinessScope::Ygdk.ttl_seconds(),
    ) {
        (Some(issued_at), Some(ttl)) => state.ygdk.store_credential_with_lease(
            generation,
            credential.clone(),
            issued_at,
            issued_at.saturating_add(ttl),
        ),
        _ => state.ygdk.store_credential(generation, credential.clone()),
    };
    if !stored {
        return Err(UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            true,
            "阳光打卡业务会话在登录期间已失效",
        ));
    }
    Ok(credential)
}

async fn oauth_code(runtime: &mut ClientRuntime, generation: u64) -> Result<String> {
    let initial = url::Url::parse(OAUTH_URL).expect("固定阳光打卡授权地址");
    let mode = runtime.mode();
    http::follow_auth_redirects(
        runtime,
        initial,
        &[],
        REDIRECT_LIMIT,
        |r| ensure_active_generation(r, generation),
        |_, expected, response| {
            if response.final_url != expected {
                validate_oauth_target(&response.final_url, mode)?;
                if let Some(code) = code_from_url(&response.final_url) {
                    return Ok(Done(code));
                }
            }
            if !http::is_redirect_status(response.status) {
                return Err(error("阳光打卡登录跳转缺少目标地址"));
            }
            let next =
                http::response_redirect_url(response, mode, false).map_err(
                    |reason| match reason {
                        RedirectReject::MissingLocation => error("阳光打卡登录跳转缺少目标地址"),
                        RedirectReject::InvalidUrl => error("阳光打卡登录跳转地址无效"),
                        _ => error("阳光打卡登录跳转目标未通过验证"),
                    },
                )?;
            if !is_oauth_upstream(&next) {
                return Err(error("阳光打卡登录跳转目标未通过验证"));
            }
            if let Some(code) = code_from_url(next.as_str()) {
                return Ok(Done(code));
            }
            Ok(Continue(next))
        },
    )
    .await?
    .ok_or_else(|| error("阳光打卡登录跳转次数超限"))
}

pub(super) fn validate_oauth_target(raw: &str, mode: ConnectionMode) -> Result<()> {
    let parsed = http::unwrap_route_target(raw, mode)
        .map_err(|_| error("阳光打卡登录跳转目标未通过验证"))?;
    if is_oauth_upstream(&parsed) {
        Ok(())
    } else {
        Err(error("阳光打卡登录跳转目标未通过验证"))
    }
}

fn is_oauth_upstream(url: &url::Url) -> bool {
    crate::connection::is_valid_auth_target(
        url,
        &["app.buaa.edu.cn", "ygdk.buaa.edu.cn"],
        true,
        &[],
    ) || (url.path() == "/login"
        && crate::connection::is_valid_auth_target(url, &["sso.buaa.edu.cn"], true, &[]))
}

pub(super) fn code_from_url(raw: &str) -> Option<String> {
    let direct = crate::connection::from_webvpn_url(raw).ok()?;
    let url = url::Url::parse(&direct).ok()?;
    if !crate::connection::is_valid_auth_target(&url, &["ygdk.buaa.edu.cn"], true, &[])
        || url.path() != "/"
    {
        return None;
    }
    let from_query = |query: &str| {
        query.split('&').find_map(|pair| {
            let (key, value) = pair.split_once('=')?;
            (key == "code")
                .then(|| percent_decode(value))
                .filter(|value| !value.trim().is_empty())
        })
    };
    url.query().and_then(from_query).or_else(|| {
        let (route, query) = url.fragment()?.split_once('?')?;
        (route == "/home").then(|| from_query(query)).flatten()
    })
}

pub(super) fn percent_decode(value: &str) -> String {
    let decoded = percent_encoding::percent_decode_str(value);
    decoded
        .clone()
        .decode_utf8()
        .unwrap_or_else(|_| decoded.decode_utf8_lossy())
        .into_owned()
}
