//! 博雅业务登录与加密 API 请求。
#![allow(clippy::missing_errors_doc)]

use serde_json::Value;

use super::crypto::{decrypt_response, encrypt_request};
use super::parser::{envelope, rejected};
use super::{BykcCredential, error};
use crate::domain::ConnectionMode;
use crate::error::{Result, UbaaError};
use crate::ports::HttpRequest;

pub(super) const BASE_URL: &str = "https://bykc.buaa.edu.cn";
pub(super) const LOGIN_URL: &str = "https://bykc.buaa.edu.cn/sscv/cas/login";

/// 通过 CAS 跳转获取博雅业务令牌。
pub(crate) async fn ensure_login(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<BykcCredential> {
    super::super::require_session(runtime)?;
    let state = runtime.feature_state();
    if let Some(value) = state.bykc.credential() {
        return Ok(value);
    }
    let _guard = state.bykc.login_guard().await;
    if let Some(value) = state.bykc.credential() {
        return Ok(value);
    }
    let generation = state.bykc.generation();
    let store = |token| {
        let value = BykcCredential { token };
        if !state.bykc.store_credential(generation, value.clone()) {
            return Err(UbaaError::replaced_session());
        }
        Ok(value)
    };
    let mut current = runtime.url(LOGIN_URL)?;
    let mode = runtime.mode();
    for _ in 0..8 {
        let response = runtime.request(HttpRequest::get(current.clone())).await?;
        crate::features::http::check_primary_auth(runtime, &response, &current)?;
        let final_target = resolve_login_target(&response.final_url, "")?;
        validate_login_target(&final_target, mode)?;
        if let Some(token) = token_from_valid_target(&final_target, mode) {
            return store(token);
        }
        let location = response
            .header_first("location")
            .ok_or_else(|| error("博雅登录跳转缺少目标地址"))?;
        let routed_base =
            url::Url::parse(&response.final_url).map_err(|_| error("博雅登录跳转地址无效"))?;
        let routed_target = routed_base
            .join(location)
            .map_err(|_| error("博雅登录跳转地址无效"))?;
        if !crate::connection::is_safe_redirect_authority(&routed_target)
            && !crate::connection::is_valid_webvpn_gateway(&routed_target)
        {
            return Err(error("博雅登录跳转地址包含不安全的用户信息或端口"));
        }
        let target = resolve_login_target(&response.final_url, location)?;
        validate_login_target(&target, mode)?;
        if let Some(token) = token_from_valid_target(&target, mode) {
            return store(token);
        }
        // 业务跳转必须继续沿用当前路线，WebVPN 模式不能回落到直连地址。
        current = runtime.url(&target)?;
    }
    Err(error("博雅登录跳转次数超过限制"))
}

pub(super) fn token_from_valid_target(raw: &str, mode: ConnectionMode) -> Option<String> {
    let parsed = url::Url::parse(raw).ok()?;
    if (mode == ConnectionMode::Direct
        && parsed
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn")))
        || !parsed
            .host_str()
            .is_some_and(|host| host.eq_ignore_ascii_case("bykc.buaa.edu.cn"))
        || !crate::connection::is_valid_auth_target(&parsed, &["bykc.buaa.edu.cn"], true, &[])
        || parsed.path() != "/cas-login"
    {
        return None;
    }
    parsed
        .query_pairs()
        .find(|(k, _)| k == "token")
        .map(|(_, v)| v.into_owned())
        .filter(|v| !v.is_empty())
}

pub(super) fn validate_login_target(raw: &str, mode: ConnectionMode) -> Result<()> {
    let parsed = url::Url::parse(raw).map_err(|_| error("博雅登录跳转地址无效"))?;
    let is_gateway = parsed
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn"));
    let valid = if is_gateway {
        mode == ConnectionMode::WebVpn && crate::connection::is_valid_webvpn_gateway(&parsed)
    } else {
        crate::connection::is_valid_auth_target(
            &parsed,
            &["sso.buaa.edu.cn", "bykc.buaa.edu.cn"],
            true,
            &[],
        )
    };
    if valid {
        Ok(())
    } else {
        Err(error("博雅登录跳转到未允许的主机、协议或端口"))
    }
}

pub(super) fn resolve_login_target(final_url: &str, location: &str) -> Result<String> {
    crate::connection::business_redirect_target(final_url, location)
        .map(|target| target.to_string())
}

pub(super) async fn request_api(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: Value,
) -> Result<Value> {
    request_api_inner(runtime, api_name, payload, ApiRequestKind::Read).await
}

pub(super) async fn request_preflight_api(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: Value,
) -> Result<Value> {
    request_api_inner(runtime, api_name, payload, ApiRequestKind::WritePreflight).await
}

pub(super) async fn request_write_api(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: Value,
) -> Result<Value> {
    request_api_inner(runtime, api_name, payload, ApiRequestKind::Write).await
}

#[derive(Clone, Copy, Eq, PartialEq)]
enum ApiRequestKind {
    Read,
    WritePreflight,
    Write,
}

async fn request_api_inner(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: Value,
    kind: ApiRequestKind,
) -> Result<Value> {
    for attempt in 0..2 {
        let credential = ensure_login(runtime).await?;
        let result = request_once(runtime, api_name, &payload, kind, &credential).await;
        if kind != ApiRequestKind::Write
            && attempt == 0
            && result
                .as_ref()
                .is_err_and(UbaaError::is_business_authentication)
        {
            continue;
        }
        return result;
    }
    unreachable!("博雅业务登录只重试一次")
}

async fn request_once(
    runtime: &mut crate::runtime::ClientRuntime,
    api_name: &str,
    payload: &Value,
    kind: ApiRequestKind,
    credential: &BykcCredential,
) -> Result<Value> {
    let timestamp = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_err(|_| error("系统时间无效"))?
        .as_millis();
    let timestamp = i64::try_from(timestamp).map_err(|_| error("系统时间无效"))?;
    let encrypted = encrypt_request(&payload.to_string(), timestamp)?;
    let url = runtime.url(&format!("{BASE_URL}/sscv/{api_name}"))?;
    let mut request = HttpRequest::post(&url, encrypted.encrypted_data.clone().into_bytes());
    request.headers.insert(
        "Content-Type".into(),
        "application/json; charset=UTF-8".into(),
    );
    request
        .headers
        .insert("Accept".into(), "application/json".into());
    request.headers.insert(
        "Referer".into(),
        runtime.url("https://bykc.buaa.edu.cn/system/course-select")?,
    );
    request
        .headers
        .insert("Origin".into(), runtime.url(BASE_URL)?);
    request
        .headers
        .insert("auth_token".into(), credential.token.clone());
    request
        .headers
        .insert("authtoken".into(), credential.token.clone());
    request.headers.insert("ak".into(), encrypted.ak);
    request.headers.insert("sk".into(), encrypted.sk);
    request.headers.insert("ts".into(), encrypted.ts);
    let response = if kind == ApiRequestKind::Write {
        runtime.request_non_idempotent(request).await?
    } else {
        runtime.request(request).await?
    };
    if kind != ApiRequestKind::Write {
        crate::features::http::check_primary_auth(runtime, &response, &url)?;
    }
    if response.status == 401 {
        runtime
            .feature_state()
            .bykc
            .clear_credential_if_matches(credential);
    }
    if response.status != 200 {
        return Err(if kind == ApiRequestKind::Write {
            write_outcome_unknown().with_response(&response.body, Some(response.status))
        } else {
            super::super::http::http_status_error(&response, "博雅").with_business_authentication()
        });
    }
    let text = super::super::body(&response);
    let plain = decrypt_response(&text, &encrypted.aes_key).unwrap_or(text);
    let parsed = match kind {
        ApiRequestKind::Read => envelope(&plain),
        ApiRequestKind::WritePreflight => preflight_envelope(&plain),
        ApiRequestKind::Write => write_envelope(&plain),
    };
    parsed.map_err(|error| error.with_http_status(response.status))
}

fn preflight_envelope(body: &str) -> Result<Value> {
    preflight_envelope_value(body)
        .map_err(|error| error.with_business_response(body.as_bytes(), None, "status"))
}

fn preflight_envelope_value(body: &str) -> Result<Value> {
    let value: Value = serde_json::from_str(body).map_err(|_| {
        UbaaError::parse_error("博雅资格核对响应无法解析")
            .with_diagnostic("preflight", "json_invalid")
    })?;
    let object = value
        .as_object()
        .ok_or_else(|| error("博雅预检响应结构无效"))?;
    let status = object
        .get("status")
        .and_then(Value::as_str)
        .ok_or_else(|| error("博雅预检响应缺少有效状态"))?;
    if status != "0" {
        return Err(rejected(object).with_diagnostic("preflight", "business_rejected"));
    }
    object
        .get("data")
        .filter(|value| !value.is_null())
        .cloned()
        .ok_or_else(|| error("博雅预检响应缺少数据"))
}

fn write_envelope(body: &str) -> Result<Value> {
    let unknown =
        || write_outcome_unknown().with_business_response(body.as_bytes(), None, "status");
    let value: Value = serde_json::from_str(body).map_err(|_| unknown())?;
    let object = value.as_object().ok_or_else(&unknown)?;
    let status = object
        .get("status")
        .and_then(Value::as_str)
        .ok_or_else(unknown)?;
    if status != "0" {
        return Err(rejected(object).with_business_response(body.as_bytes(), None, "status"));
    }
    Ok(object.get("data").cloned().unwrap_or(Value::Null))
}

#[track_caller]
pub(super) fn write_outcome_unknown() -> UbaaError {
    UbaaError::outcome_unknown("博雅写入结果未知，请先刷新状态再决定是否重试")
}

#[cfg(test)]
mod tests {
    use super::write_envelope;
    use crate::error::ErrorCode;

    fn assert_outcome_unknown(body: &str) {
        let error = write_envelope(body).expect_err("不能确认写入结果时必须返回结果未知");
        assert_eq!(error.code, ErrorCode::OutcomeUnknown);
        assert!(!error.retryable);
    }

    #[test]
    fn 写入响应缺少_status_时结果未知且不可自动重试() {
        assert_outcome_unknown(r#"{"data":{"message":"不可确认"}}"#);
    }

    #[test]
    fn 写入响应_status_不是字符串时结果未知且不可自动重试() {
        assert_outcome_unknown(r#"{"status":0,"data":{"message":"不可确认"}}"#);
    }

    #[test]
    fn 非零写入状态即使_success_为真也按冻结错误字段返回确定失败() {
        for (body, expected_message) in [
            (
                r#"{"status":"1","success":true,"errmsg":"报名失败，该课程人数已满","msg":"备用错误","data":{"message":"不得返回"}}"#,
                "报名失败，该课程人数已满",
            ),
            (
                r#"{"status":"2","success":true,"msg":"已报名过该课程，请不要重复报名","data":{"message":"不得返回"}}"#,
                "已报名过该课程，请不要重复报名",
            ),
        ] {
            let error = write_envelope(body).expect_err("非零 status 不得被 success=true 覆盖");
            assert_eq!(error.code, ErrorCode::BusinessRejected);
            assert_eq!(error.message, expected_message);
            assert!(!error.retryable);
        }
    }
}
