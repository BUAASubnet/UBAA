//! 阳光打卡 OAuth 跳转、业务登录与路线内凭据。

use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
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
    let mut current = OAUTH_URL.to_owned();
    let mode = runtime.mode();
    for _ in 0..REDIRECT_LIMIT {
        validate_oauth_target(&current, mode)?;
        let expected = runtime.url(&current)?;
        let response = runtime
            .request_with_pre_send_check(HttpRequest::get(&expected), |runtime| {
                ensure_active_generation(runtime, generation)
            })
            .await?;
        ensure_active_generation(runtime, generation)?;
        crate::features::http::check_primary_auth(runtime, &response, &expected)?;
        validate_oauth_target(&response.final_url, mode)?;
        if let Some(code) = code_from_url(&response.final_url) {
            return Ok(code);
        }
        let location = response
            .header_first("location")
            .ok_or_else(|| error("阳光打卡登录跳转缺少目标地址"))?;
        let base =
            url::Url::parse(&response.final_url).map_err(|_| error("阳光打卡登录跳转地址无效"))?;
        current = base
            .join(location)
            .map_err(|_| error("阳光打卡登录跳转地址无效"))?
            .to_string();
        validate_oauth_target(&current, mode)?;
        if let Some(code) = code_from_url(&current) {
            return Ok(code);
        }
    }
    Err(error("阳光打卡登录跳转次数超限"))
}

pub(super) fn validate_oauth_target(raw: &str, mode: ConnectionMode) -> Result<()> {
    let parsed = url::Url::parse(raw).map_err(|_| error("阳光打卡登录跳转地址无效"))?;
    let is_gateway = parsed.host_str().is_some_and(|host| {
        host.trim_end_matches('.')
            .eq_ignore_ascii_case("d.buaa.edu.cn")
    });
    let valid = if is_gateway {
        if mode != ConnectionMode::WebVpn || !crate::connection::is_valid_webvpn_gateway(&parsed) {
            false
        } else {
            // 网关本身安全不等于其编码的上游安全。先解包，再检查内层
            // authority，防止自定义端口或用户信息借助 WebVPN 外壳进入请求。
            crate::connection::from_webvpn_url(raw)
                .ok()
                .and_then(|decoded| url::Url::parse(&decoded).ok())
                .is_some_and(|decoded| is_oauth_upstream(&decoded))
        }
    } else {
        is_oauth_upstream(&parsed)
    };
    if valid {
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
    // 冻结 Ktor 解码只处理百分号，不将 + 当空格，也不将值中的 & 当分隔符。
    let encoded = format!("value={}", value.replace('&', "%26").replace('+', "%2B"));
    url::form_urlencoded::parse(encoded.as_bytes())
        .next()
        .map_or_else(|| value.to_owned(), |(_, v)| v.into_owned())
}
