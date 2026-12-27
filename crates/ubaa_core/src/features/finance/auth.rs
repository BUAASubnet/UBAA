//! 财务门户与查询系统的路线内认证。
use super::parser::failure;
use crate::domain::{ConnectionMode, SecretValue};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::features::http::{
    self,
    AuthRedirectStep::{Continue, Done},
    RedirectReject,
};
use crate::internal::route_state::FinanceCredential;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use url::Url;

pub(super) fn check(runtime: &ClientRuntime, generation: u64) -> Result<()> {
    crate::features::require_session(runtime)?;
    if runtime.feature_state().finance.generation() != generation {
        return Err(required().with_business_authentication());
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
    check_http_response(response, expected)?;
    http::check_primary_auth(runtime, response, expected)
}

fn check_http_response(response: &HttpResponse, expected: &str) -> Result<()> {
    if response.final_url != expected {
        return Err(failure("redirect", "final_url_unexpected"));
    }
    if matches!(response.status, 408 | 429 | 500..=599) {
        return Err(http::http_status_error(response, "财务"));
    }
    Ok(())
}

#[track_caller]
fn required() -> UbaaError {
    UbaaError::new(
        ErrorCode::AuthenticationRequired,
        ErrorKind::Authentication,
        false,
        "财务会话需要恢复，请重新登录后重试",
    )
}
pub(super) fn target(raw: &str, mode: ConnectionMode) -> Result<Url> {
    let url = http::unwrap_route_target(raw, mode).map_err(|reason| match reason {
        RedirectReject::InvalidUrl => failure("redirect", "url_invalid"),
        _ => redirect_error(reason, mode, false),
    })?;
    validate_target(url)
}

fn validate_target(mut url: Url) -> Result<Url> {
    if !crate::connection::is_valid_auth_target(
        &url,
        &[
            "sso.buaa.edu.cn",
            "icw.buaa.edu.cn",
            "chaxun.icw.buaa.edu.cn",
        ],
        false,
        &[],
    ) || url.fragment().is_some()
    {
        return Err(failure("redirect", "target_not_allowed"));
    }
    let allowed = match url.host_str() {
        Some("sso.buaa.edu.cn") => url.path() == "/login",
        Some("icw.buaa.edu.cn") => matches!(
            url.path(),
            "/checkbuaa.aspx" | "/Newindex.aspx" | "/jump.aspx"
        ),
        Some("chaxun.icw.buaa.edu.cn") => url.path() == "/gxzhcxzhb/login",
        _ => false,
    };
    if !allowed {
        return Err(failure("redirect", "target_path_unexpected"));
    }
    // Direct 已观察到同路径 HTTP→HTTPS 跳转；CAS service 字符串保持原值。
    http::upgrade_sso_http(&mut url);
    if url.scheme() == "http" {
        url.set_scheme("https")
            .map_err(|()| failure("redirect", "scheme_invalid"))?;
    }
    Ok(url)
}
async fn get(runtime: &mut ClientRuntime, url: &Url, generation: u64) -> Result<HttpResponse> {
    let expected = runtime.url(url.as_str())?;
    let response = runtime
        .request_with_pre_send_check(HttpRequest::get(&expected), |r| check(r, generation))
        .await?;
    check_response(runtime, &response, &expected, generation)?;
    Ok(response)
}
pub(super) async fn ensure(runtime: &mut ClientRuntime) -> Result<FinanceCredential> {
    crate::features::require_session(runtime)?;
    let state = runtime.feature_state();
    let _guard = state.finance.login_guard().await;
    if let Some(value) = state.finance.credential() {
        return Ok(value);
    }
    let generation = state.finance.generation();
    portal(runtime, generation).await?;
    let jump = target(
        "https://icw.buaa.edu.cn/jump.aspx?sysid=wscx",
        runtime.mode(),
    )?;
    let response = get(runtime, &jump, generation).await?;
    if response.status != 302 {
        return Err(failure("query_jump", "jump_status_invalid")
            .with_response(&response.body, Some(response.status)));
    }
    let location = http::response_redirect_url(&response, runtime.mode(), false)
        .map_err(|reason| redirect_error(reason, runtime.mode(), false))?;
    let location = validate_target(location)?;
    if location.host_str() != Some("chaxun.icw.buaa.edu.cn")
        || location.path() != "/gxzhcxzhb/login"
    {
        return Err(failure("redirect", "query_target_unexpected"));
    }
    let field = |name: &str| -> Result<String> {
        let values: Vec<_> = location.query_pairs().filter(|(k, _)| k == name).collect();
        if values.len() != 1 || values[0].1.is_empty() {
            return Err(failure("authentication", "login_parameter_missing"));
        }
        Ok(values[0].1.to_string())
    };
    let user = field("Userid")?;
    let body = url::form_urlencoded::Serializer::new(String::new())
        .append_pair("username", &user)
        .append_pair("password", &field("Cypt")?)
        .append_pair("yzm", "yzm")
        .append_pair("stamp", &field("Stamp")?)
        .finish();
    let expected = runtime.url("https://chaxun.icw.buaa.edu.cn/api-zhcx/login")?;
    let request = HttpRequest::post(&expected, body.into_bytes())
        .with_header("Content-Type", "application/x-www-form-urlencoded")
        .with_header("Referer", runtime.url(location.as_str())?);
    let response = runtime
        .request_with_pre_send_check(request, |r| check(r, generation))
        .await?;
    check_response(runtime, &response, &expected, generation)?;
    if response.status != 200 {
        return Err(failure("query_login", "login_http_status_invalid")
            .with_response(&response.body, Some(response.status)));
    }
    let value = super::parser::envelope(&response.body, "query_login")
        .map_err(|error| error.with_http_status(response.status))?;
    let token = match value.get("token") {
        None => Err(failure("query_login", "token_missing")),
        Some(serde_json::Value::Null) => Err(failure("query_login", "token_null")),
        Some(serde_json::Value::String(token)) if token.is_empty() => {
            Err(failure("query_login", "token_empty"))
        }
        Some(serde_json::Value::String(token)) => Ok(token.as_str()),
        Some(_) => Err(failure("query_login", "token_type_invalid")),
    }
    .map_err(|e| e.with_business_response(&response.body, Some(response.status), "code"))?;
    let credential = FinanceCredential {
        generation,
        user,
        token: SecretValue::new(token),
    };
    if !state
        .finance
        .store_credential(generation, credential.clone())
    {
        return Err(required()
            .with_business_authentication()
            .with_diagnostic_default("authentication", "session_generation_changed"));
    }
    Ok(credential)
}

fn redirect_error(reason: RedirectReject, mode: ConnectionMode, portal: bool) -> UbaaError {
    let reason = match reason {
        RedirectReject::MissingLocation if portal => "portal_location_missing",
        RedirectReject::MissingLocation => "location_missing",
        RedirectReject::InvalidUrl if portal => "portal_location_invalid",
        RedirectReject::InvalidUrl => "location_invalid",
        RedirectReject::InvalidGateway if mode == ConnectionMode::Direct => {
            "webvpn_route_unexpected"
        }
        RedirectReject::InvalidGateway | RedirectReject::InvalidWrapper => "webvpn_url_invalid",
    };
    failure("redirect", reason)
}

async fn portal(runtime: &mut ClientRuntime, generation: u64) -> Result<()> {
    let mode = runtime.mode();
    let initial = target(
        "https://sso.buaa.edu.cn/login?service=http%3A%2F%2Ficw.buaa.edu.cn%2Fcheckbuaa.aspx",
        mode,
    )?;
    http::follow_auth_redirects(
        runtime,
        initial,
        &[],
        12,
        |r| check(r, generation),
        |current, expected, response| {
            check_http_response(response, expected)?;
            if response.status == 200 {
                if current.host_str() == Some("sso.buaa.edu.cn") {
                    return Err(required()
                        .with_main_session_invalidated()
                        .with_diagnostic_default("authentication", "portal_login_required"));
                }
                if current.host_str() == Some("icw.buaa.edu.cn")
                    && current.path() == "/Newindex.aspx"
                {
                    return Ok(Done(()));
                }
                return Err(failure("redirect", "portal_target_missing"));
            }
            if !http::is_redirect_status(response.status) {
                return Err(failure("portal_login", "portal_status_invalid")
                    .with_response(&response.body, Some(response.status)));
            }
            let next = http::response_redirect_url(response, mode, false)
                .map_err(|reason| redirect_error(reason, mode, true))?;
            validate_target(next).map(Continue)
        },
    )
    .await?
    .ok_or_else(|| failure("redirect", "portal_target_missing"))
}
