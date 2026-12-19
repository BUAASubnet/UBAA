use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::HttpRequest;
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

fn required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "宿舍系统会话需要恢复，请重新登录后重试",
    )
    .with_business_authentication()
}

fn check(runtime: &ClientRuntime, generation: u64) -> Result<()> {
    crate::features::require_session(runtime)?;
    if runtime.feature_state().dormitory.generation() != generation {
        return Err(required());
    }
    Ok(())
}

fn direct_url(raw: &str) -> Result<Url> {
    Url::parse(&crate::connection::from_webvpn_url(raw)?)
        .map_err(|_| failure("dormitory_redirect", "url_invalid"))
}

fn validate_target(raw: &str, mode: ConnectionMode) -> Result<()> {
    let outer = Url::parse(raw).map_err(|_| failure("dormitory_redirect", "url_invalid"))?;
    if outer.host_str() == Some("d.buaa.edu.cn")
        && (mode != ConnectionMode::WebVpn || !crate::connection::is_valid_webvpn_gateway(&outer))
    {
        return Err(failure("dormitory_redirect", "gateway_invalid"));
    }
    let url = direct_url(raw)?;
    if !crate::connection::is_valid_auth_target(
        &url,
        &["app.buaa.edu.cn", "sso.buaa.edu.cn", "gy.buaa.edu.cn"],
        true,
        &[],
    ) {
        return Err(failure("dormitory_redirect", "host_not_allowed"));
    }
    let allowed = match url.host_str() {
        Some("app.buaa.edu.cn") => matches!(
            url.path(),
            "/uc/api/oauth/index" | "/uc/wap/login" | "/a_buaa/api/cas/index"
        ),
        Some("sso.buaa.edu.cn") => url.path() == "/login",
        Some("gy.buaa.edu.cn") => {
            matches!(url.path(), "/appsys/buaaCASLogin/oauthLogin" | "/wxweb/")
        }
        _ => false,
    };
    if allowed {
        Ok(())
    } else {
        Err(failure("dormitory_redirect", "path_not_allowed"))
    }
}

pub(super) fn next_target(final_url: &Url, location: &str) -> Result<Url> {
    let next = final_url
        .join(location)
        .map_err(|_| failure("dormitory_oauth", "location_invalid"))?;
    direct_url(next.as_str())
}

async fn oauth(runtime: &mut ClientRuntime, generation: u64) -> Result<()> {
    let mut start =
        Url::parse(APP_OAUTH).map_err(|_| failure("dormitory_oauth", "start_invalid"))?;
    start
        .query_pairs_mut()
        .append_pair("redirect", OAUTH_CALLBACK)
        .append_pair("appid", APP_ID)
        .append_pair("state", "STATE");
    let mut current = start.to_string();
    for _ in 0..REDIRECT_LIMIT {
        validate_target(&current, runtime.mode())?;
        let expected = runtime.url(&current)?;
        let response = runtime
            .request_with_pre_send_check(HttpRequest::get(expected), |runtime| {
                check(runtime, generation)
            })
            .await?;
        check(runtime, generation)?;
        let final_url = direct_url(&response.final_url)?;
        let location = response
            .header_first("location")
            .ok_or_else(|| failure("dormitory_oauth", "location_missing"))?;
        let next = next_target(&final_url, location)?;
        if final_url.host_str() == Some("gy.buaa.edu.cn")
            && final_url.path() == "/appsys/buaaCASLogin/oauthLogin"
        {
            let query = final_url
                .query_pairs()
                .collect::<std::collections::BTreeMap<_, _>>();
            if query.get("state").map(AsRef::as_ref) != Some("STATE")
                || query.get("code").is_none_or(|value| value.is_empty())
            {
                return Err(failure("dormitory_oauth", "callback_query_invalid"));
            }
            if next.host_str() == Some("gy.buaa.edu.cn") && next.path() == "/wxweb/" {
                return Ok(());
            }
            return Err(failure("dormitory_oauth", "callback_target_invalid"));
        }
        current = next.to_string();
    }
    Err(failure("dormitory_oauth", "redirect_limit"))
}

pub(super) async fn ensure_token(runtime: &mut ClientRuntime) -> Result<String> {
    crate::features::require_session(runtime)?;
    let state = runtime.feature_state();
    if let Some(token) = state.dormitory.token() {
        return Ok(token);
    }
    let _guard = state.dormitory.login_guard().await;
    if let Some(token) = state.dormitory.token() {
        return Ok(token);
    }
    let generation = state.dormitory.generation();
    oauth(runtime, generation).await?;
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
    check(runtime, generation)?;
    if response.status != 200 || response.final_url != expected {
        return Err(failure("dormitory_caslogin", "response_invalid"));
    }
    let value: Value = serde_json::from_slice(&response.body)
        .map_err(|_| failure("dormitory_caslogin", "json_invalid"))?;
    if value.get("code").and_then(Value::as_i64) != Some(0) {
        return Err(required().with_diagnostic("dormitory_caslogin", "business_rejected"));
    }
    let token = value
        .get("token")
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .ok_or_else(|| failure("dormitory_caslogin", "token_missing"))?;
    if !state.dormitory.store_credential(generation, token.clone()) {
        return Err(required().with_diagnostic("dormitory_caslogin", "generation_changed"));
    }
    Ok(token)
}

pub(super) fn timestamp_millis(runtime: &ClientRuntime) -> Result<i64> {
    runtime
        .now()
        .duration_since(std::time::UNIX_EPOCH)
        .ok()
        .and_then(|value| i64::try_from(value.as_millis()).ok())
        .ok_or_else(|| failure("dormitory_time", "timestamp_invalid"))
}

pub(super) async fn personsn(runtime: &mut ClientRuntime, token: &str) -> Result<String> {
    let generation = runtime.feature_state().dormitory.generation();
    let expected = runtime.url(USER_INFO)?;
    let response = runtime
        .request_with_pre_send_check(
            HttpRequest::get(expected.clone()).with_header("token", token),
            |runtime| check(runtime, generation),
        )
        .await?;
    check(runtime, generation)?;
    if response.status != 200 || response.final_url != expected {
        return Err(failure("dormitory_user", "response_invalid"));
    }
    let value: Value = serde_json::from_slice(&response.body)
        .map_err(|_| failure("dormitory_user", "json_invalid"))?;
    if value.get("code").and_then(Value::as_i64) != Some(0) {
        runtime
            .feature_state()
            .dormitory
            .clear_credential_if_matches(&token.to_owned());
        return Err(required().with_diagnostic("dormitory_user", "business_rejected"));
    }
    value
        .get("user")
        .and_then(|user| user.get("username"))
        .and_then(Value::as_str)
        .map(str::trim)
        .filter(|value| !value.is_empty())
        .map(str::to_owned)
        .ok_or_else(|| failure("dormitory_user", "username_missing"))
}
