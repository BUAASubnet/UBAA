//! 公寓系统路线内 OAuth 跳转、业务令牌换取与当前学号读取。

use crate::domain::{ConnectionMode, SecretValue};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::DormitoryCredential;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use serde_json::Value;
use url::Url;

use super::parser::failure;

const APP_OAUTH: &str = "https://app.buaa.edu.cn/uc/api/oauth/index";
const APP_ID: &str = "200200324171610684";
const OAUTH_CALLBACK: &str = "https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin";
const CAS_LOGIN: &str = "https://gy.buaa.edu.cn/appsys/buaaCASLogin/caslogin";
const USER_INFO: &str = "https://gy.buaa.edu.cn/appsys/sys/user/info";
const REDIRECT_LIMIT: usize = 10;

#[track_caller]
fn required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "宿舍系统会话需要恢复，请重新登录后重试",
    )
}

#[track_caller]
pub(super) fn business_expired(stage: &'static str, reason: &'static str) -> UbaaError {
    required()
        .with_business_authentication()
        .with_diagnostic(stage, reason)
}

pub(super) fn check(runtime: &ClientRuntime, generation: u64) -> Result<()> {
    crate::features::require_session(runtime)?;
    if runtime.feature_state().dormitory.generation() != generation {
        return Err(business_expired("dormitory_auth", "generation_changed"));
    }
    Ok(())
}

pub(super) fn check_response(
    runtime: &ClientRuntime,
    response: &HttpResponse,
    expected: &str,
    generation: u64,
) -> Result<()> {
    check(runtime, generation)?;
    if response.final_url != expected {
        return Err(
            failure("dormitory_redirect", "final_url_unexpected").with_http_status(response.status)
        );
    }
    // WebVPN 网关缺少会话时会用 302 /login 拦截业务请求；识别为主会话失效以便自动恢复。
    if runtime.mode() == ConnectionMode::WebVpn
        && response.status == 302
        && response.header_first("location").is_some_and(|location| {
            Url::parse(expected)
                .and_then(|base| base.join(location))
                .is_ok_and(|url| {
                    crate::connection::is_valid_webvpn_gateway(&url)
                        && url.path() == "/login"
                        && url.query().is_none()
                        && url.fragment().is_none()
                })
        })
    {
        return Err(required()
            .with_main_session_invalidated()
            .with_diagnostic("authentication", "gateway_session_required")
            .with_http_status(response.status));
    }
    Ok(())
}

fn validate_request_target(url: &Url) -> Result<()> {
    if !crate::connection::is_valid_auth_target(
        url,
        &["app.buaa.edu.cn", "sso.buaa.edu.cn", "gy.buaa.edu.cn"],
        true,
        &[],
    ) || url.fragment().is_some()
    {
        return Err(failure("dormitory_redirect", "host_not_allowed"));
    }
    let allowed = match url.host_str() {
        Some("app.buaa.edu.cn") => matches!(
            url.path(),
            "/uc/api/oauth/index" | "/uc/wap/login" | "/a_buaa/api/cas/index"
        ),
        Some("sso.buaa.edu.cn") => url.path() == "/login",
        Some("gy.buaa.edu.cn") => url.path() == "/appsys/buaaCASLogin/oauthLogin",
        _ => false,
    };
    if allowed {
        Ok(())
    } else {
        Err(failure("dormitory_redirect", "path_not_allowed"))
    }
}

pub(super) fn next_target(current_raw: &str, location: &str, mode: ConnectionMode) -> Result<Url> {
    let current =
        Url::parse(current_raw).map_err(|_| failure("dormitory_oauth", "current_url_invalid"))?;
    let joined = current
        .join(location)
        .map_err(|_| failure("dormitory_oauth", "location_invalid"))?;
    if joined
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn"))
        && (mode != ConnectionMode::WebVpn || !crate::connection::is_valid_webvpn_gateway(&joined))
    {
        return Err(failure("dormitory_redirect", "gateway_invalid"));
    }
    let mut upstream = crate::connection::business_redirect_target(current_raw, location)
        .map_err(|_| failure("dormitory_oauth", "location_invalid"))?;
    if upstream.scheme() == "http"
        && upstream
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"))
        && upstream.port_or_known_default() == Some(80)
    {
        upstream
            .set_scheme("https")
            .map_err(|()| failure("dormitory_redirect", "scheme_invalid"))?;
    }
    Ok(upstream)
}

async fn oauth(runtime: &mut ClientRuntime, generation: u64) -> Result<()> {
    let mut current =
        Url::parse(APP_OAUTH).map_err(|_| failure("dormitory_oauth", "start_invalid"))?;
    current
        .query_pairs_mut()
        .append_pair("redirect", OAUTH_CALLBACK)
        .append_pair("appid", APP_ID)
        .append_pair("state", "STATE");
    for _ in 0..REDIRECT_LIMIT {
        validate_request_target(&current)?;
        let expected = runtime.url(current.as_str())?;
        let response = runtime
            .request_with_pre_send_check(HttpRequest::get(expected.clone()), |runtime| {
                check(runtime, generation)
            })
            .await?;
        check_response(runtime, &response, &expected, generation)?;
        if response.status == 401
            || (response.status == 200
                && (current.host_str() == Some("sso.buaa.edu.cn")
                    || (current.host_str() == Some("app.buaa.edu.cn")
                        && current.path() == "/uc/wap/login")))
        {
            return Err(required()
                .with_main_session_invalidated()
                .with_diagnostic("authentication", "sso_login_required")
                .with_http_status(response.status));
        }
        if !matches!(response.status, 301 | 302 | 303 | 307 | 308) {
            return Err(crate::features::http::http_status_error(
                &response,
                "宿舍查询",
            ));
        }
        let location = response
            .header_first("location")
            .ok_or_else(|| failure("dormitory_oauth", "location_missing"))?;
        let next = next_target(&response.final_url, location, runtime.mode())?;
        if current.host_str() == Some("gy.buaa.edu.cn")
            && current.path() == "/appsys/buaaCASLogin/oauthLogin"
        {
            let query = current
                .query_pairs()
                .collect::<std::collections::BTreeMap<_, _>>();
            if query.get("state").map(AsRef::as_ref) != Some("STATE")
                || query.get("code").is_none_or(|value| value.is_empty())
            {
                return Err(failure("dormitory_oauth", "callback_query_invalid"));
            }
            if crate::connection::is_valid_auth_target(&next, &["gy.buaa.edu.cn"], true, &[])
                && next.path() == "/wxweb/"
            {
                return Ok(());
            }
            return Err(failure("dormitory_oauth", "callback_target_invalid"));
        }
        current = next;
    }
    Err(failure("dormitory_oauth", "redirect_limit"))
}

pub(super) async fn ensure_credential(runtime: &mut ClientRuntime) -> Result<DormitoryCredential> {
    crate::features::require_session(runtime)?;
    let state = runtime.feature_state();
    if let Some(credential) = state.dormitory.credential() {
        return Ok(credential);
    }
    let _guard = state.dormitory.login_guard().await;
    if let Some(credential) = state.dormitory.credential() {
        return Ok(credential);
    }
    let generation = state.dormitory.generation();
    oauth(runtime, generation).await?;

    let token = exchange_token(runtime, generation).await?;
    let username = fetch_username(runtime, generation, &token).await?;
    let credential = DormitoryCredential { username, token };
    if !state
        .dormitory
        .store_credential(generation, credential.clone())
    {
        return Err(business_expired("dormitory_caslogin", "generation_changed"));
    }
    Ok(credential)
}

async fn exchange_token(runtime: &mut ClientRuntime, generation: u64) -> Result<SecretValue> {
    let expected = runtime.url(CAS_LOGIN)?;
    let body = serde_json::json!({"t": timestamp_millis(runtime)?})
        .to_string()
        .into_bytes();
    let response = runtime
        .request_with_pre_send_check(
            HttpRequest::post(expected.clone(), body)
                .with_header("Content-Type", "application/json; charset=UTF-8")
                .with_header("Origin", "https://gy.buaa.edu.cn")
                .with_header("Referer", "https://gy.buaa.edu.cn/wxweb/"),
            |runtime| check(runtime, generation),
        )
        .await?;
    check_response(runtime, &response, &expected, generation)?;
    if response.status == 401 {
        return Err(business_expired("dormitory_caslogin", "http_unauthorized")
            .with_response(&response.body, Some(response.status)));
    }
    if response.status != 200 {
        return Err(crate::features::http::http_status_error(
            &response,
            "宿舍查询",
        ));
    }
    let value: Value = serde_json::from_slice(&response.body).map_err(|_| {
        failure("dormitory_caslogin", "json_invalid")
            .with_response(&response.body, Some(response.status))
    })?;
    if value.get("code").and_then(Value::as_i64) != Some(0) {
        return Err(business_expired("dormitory_caslogin", "business_rejected")
            .with_business_response(&response.body, Some(response.status), "code"));
    }
    let token = value
        .get("token")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .ok_or_else(|| {
            failure("dormitory_caslogin", "token_missing").with_business_response(
                &response.body,
                Some(response.status),
                "code",
            )
        })?;
    Ok(SecretValue::new(token))
}

async fn fetch_username(
    runtime: &mut ClientRuntime,
    generation: u64,
    token: &SecretValue,
) -> Result<String> {
    let expected = runtime.url(USER_INFO)?;
    let response = runtime
        .request_with_pre_send_check(
            HttpRequest::get(expected.clone()).with_header("token", token.expose_secret()),
            |runtime| check(runtime, generation),
        )
        .await?;
    check_response(runtime, &response, &expected, generation)?;
    if response.status == 401 {
        return Err(business_expired("dormitory_user", "http_unauthorized")
            .with_response(&response.body, Some(response.status)));
    }
    if response.status != 200 {
        return Err(crate::features::http::http_status_error(
            &response,
            "宿舍查询",
        ));
    }
    let value: Value = serde_json::from_slice(&response.body).map_err(|_| {
        failure("dormitory_user", "json_invalid")
            .with_response(&response.body, Some(response.status))
    })?;
    if value.get("code").and_then(Value::as_i64) != Some(0) {
        return Err(business_expired("dormitory_user", "business_rejected")
            .with_business_response(&response.body, Some(response.status), "code"));
    }
    value
        .get("user")
        .and_then(|user| user.get("username"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .ok_or_else(|| {
            failure("dormitory_user", "username_missing").with_business_response(
                &response.body,
                Some(response.status),
                "code",
            )
        })
}

pub(super) fn timestamp_millis(runtime: &ClientRuntime) -> Result<i64> {
    runtime
        .now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()
        .and_then(|value| i64::try_from(value.as_millis()).ok())
        .ok_or_else(|| failure("dormitory_time", "timestamp_invalid"))
}
