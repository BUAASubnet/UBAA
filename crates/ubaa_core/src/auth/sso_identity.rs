//! 通过 SSO 一次性票据核验身份，不访问业务落地页。

use serde_json::Value;
use url::Url;

use crate::domain::{AuthStatus, UserProfile};
use crate::error::{AuthReason, ErrorCode, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

const SERVICE: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp";
const VALIDATE: &str = "https://sso.buaa.edu.cn/serviceValidate";

pub(crate) async fn validate_status(
    runtime: &mut ClientRuntime,
    clear_workflow: &mut (dyn FnMut() + Send),
) -> Result<AuthStatus> {
    validate_status_for(runtime, clear_workflow, None).await
}

pub(crate) async fn validate_status_for(
    runtime: &mut ClientRuntime,
    clear_workflow: &mut (dyn FnMut() + Send),
    expected: Option<&str>,
) -> Result<AuthStatus> {
    let attempt = runtime
        .diagnostics()
        .pending(runtime.diagnostics().generation());
    let mut diagnostics = runtime.stage_status_diagnostics();
    match attempt
        .scope(validate(
            diagnostics.runtime,
            clear_workflow,
            false,
            expected,
        ))
        .await
    {
        Ok(status) => {
            diagnostics.discard_previous();
            diagnostics
                .runtime
                .confirm_diagnostic_identity(attempt, &status.user, || true);
            Ok(status)
        }
        Err(error) => {
            if !matches!(
                error.code,
                ErrorCode::Timeout | ErrorCode::NetworkError | ErrorCode::UpstreamUnavailable
            ) {
                diagnostics.discard_previous();
            }
            Err(error)
        }
    }
}

pub(super) async fn validate_login(
    runtime: &mut ClientRuntime,
    clear_workflow: &mut (dyn FnMut() + Send),
) -> Result<AuthStatus> {
    validate(runtime, clear_workflow, true, None).await
}

pub(super) async fn validate_ibuaa_login(
    runtime: &mut ClientRuntime,
    clear_workflow: &mut (dyn FnMut() + Send),
    account: &str,
) -> Result<AuthStatus> {
    let user = identity(runtime).await?;
    super::ibuaa::check_scope(runtime)?;
    if !user.matches_account(account)
        || runtime
            .account_name()
            .is_some_and(|previous| !user.matches_account(&previous))
    {
        return Err(
            UbaaError::authentication_required("i 北航桥接身份与登录账号不匹配")
                .with_auth_reason(AuthReason::IdentityMismatch),
        );
    }
    let (authenticated_at, last_activity) = runtime.refresh_authentication_for_login(
        clear_workflow,
        user.school_id.as_deref().or(user.username.as_deref()),
    )?;
    runtime.confirm_route_identity(&user);
    Ok(AuthStatus {
        user,
        authenticated_at,
        last_activity,
    })
}

async fn validate(
    runtime: &mut ClientRuntime,
    clear_workflow: &mut (dyn FnMut() + Send),
    login: bool,
    expected: Option<&str>,
) -> Result<AuthStatus> {
    let session = runtime.session_stamp();
    let result = identity(runtime).await;
    let isolated_login = runtime.isolated_login_username();
    let user = match result {
        Err(error)
            if isolated_login.is_none() && error.code == ErrorCode::AuthenticationRequired =>
        {
            runtime.clear_session(session, error.permits_primary_reauth(), clear_workflow)?;
            return Err(error.with_main_session_invalidated());
        }
        result => result?,
    };
    let bound_account = runtime.account_name();
    if isolated_login
        .or(bound_account.as_deref())
        .is_some_and(|id| !user.matches_account(id))
        || expected.is_some_and(|id| !user.matches_account(id))
    {
        if isolated_login.is_some() {
            return Err(
                UbaaError::authentication_required("SSO 身份与当前账号不一致")
                    .with_auth_reason(AuthReason::IdentityMismatch),
            );
        }
        runtime
            .clear_with_session(session, clear_workflow)
            .map_err(|error| error.with_auth_reason(AuthReason::IdentityMismatch))?;
        return Err(
            UbaaError::authentication_required("SSO 身份已变化，请重新登录")
                .with_main_session_invalidated()
                .with_auth_reason(AuthReason::IdentityMismatch),
        );
    }
    let (authenticated_at, last_activity) = if login {
        runtime.refresh_authentication_for_login(
            clear_workflow,
            user.school_id.as_deref().or(user.username.as_deref()),
        )?
    } else {
        runtime.refresh_authentication(clear_workflow)?
    };
    runtime.confirm_route_identity(&user);
    Ok(AuthStatus {
        user,
        authenticated_at,
        last_activity,
    })
}

pub(crate) async fn identity(runtime: &mut ClientRuntime) -> Result<UserProfile> {
    let login = runtime.url(crate::features::schedule::AAS_LOGIN_URL)?;
    let response = runtime.request(HttpRequest::get(&login)).await?;
    if response.final_url != login {
        return Err(super::upstream_changed("SSO 取票响应地址发生变化")
            .with_auth_reason(crate::error::AuthReason::RedirectInvalid));
    }
    if response.status == 401
        || (response.status == 200
            && crate::upstream::extract_execution(&super::body_text(&response)).is_some())
    {
        return Err(UbaaError::authentication_required("SSO 会话需要恢复"));
    }
    if response.status != 302 {
        return Err(super::status_error(response.status, "SSO 未返回有效票据"));
    }
    if is_webvpn_login_redirect(runtime, &response, &login) {
        return Err(UbaaError::authentication_required(
            "WebVPN 网关会话需要恢复",
        ));
    }
    let ticket = callback_ticket(&response)?;
    let mut target = Url::parse(VALIDATE).expect("固定 SSO 验票地址");
    target
        .query_pairs_mut()
        .append_pair("service", SERVICE)
        .append_pair("ticket", &ticket)
        .append_pair("format", "JSON");
    let target = runtime.url(target.as_str())?;
    let response = runtime.request(HttpRequest::get(&target)).await?;
    if response.final_url == target && is_webvpn_login_redirect(runtime, &response, &target) {
        return Err(UbaaError::authentication_required(
            "WebVPN 网关会话需要恢复",
        ));
    }
    if response.status == 401 {
        return Err(UbaaError::authentication_required("SSO 会话需要恢复"));
    }
    if response.final_url != target || response.status != 200 {
        return Err(super::status_error(response.status, "SSO 验票未完成"));
    }
    parse_identity(&response.body)
}

fn is_webvpn_login_redirect(
    runtime: &ClientRuntime,
    response: &HttpResponse,
    expected_url: &str,
) -> bool {
    runtime.mode() == crate::domain::ConnectionMode::WebVpn
        && response.status == 302
        && response.header_first("location").is_some_and(|location| {
            Url::parse(expected_url)
                .and_then(|base| base.join(location))
                .is_ok_and(|target| {
                    crate::connection::is_valid_webvpn_gateway(&target)
                        && target.path() == "/login"
                        && target.query().is_none()
                        && target.fragment().is_none()
                })
        })
}

fn callback_ticket(response: &HttpResponse) -> Result<String> {
    let raw = response
        .header_first("location")
        .ok_or_else(invalid_response)?;
    let direct = crate::connection::from_webvpn_url(raw)?;
    let target = Url::parse(&direct).map_err(|_| invalid_response())?;
    let mut ticket = None;
    let mut query = Vec::new();
    for (key, value) in target.query_pairs() {
        if key == "ticket" {
            if ticket.is_some() || value.trim().is_empty() {
                return Err(invalid_response());
            }
            ticket = Some(value.into_owned());
        } else {
            query.push((key.into_owned(), value.into_owned()));
        }
    }
    let expected = Url::parse(SERVICE).expect("固定 service");
    if target.origin() != expected.origin()
        || target.path() != expected.path()
        || !target.username().is_empty()
        || target.password().is_some()
        || target.fragment().is_some()
        || query
            != expected
                .query_pairs()
                .map(|(key, value)| (key.into_owned(), value.into_owned()))
                .collect::<Vec<_>>()
    {
        return Err(invalid_response());
    }
    ticket.ok_or_else(invalid_response)
}

fn parse_identity(body: &[u8]) -> Result<UserProfile> {
    let payload: Value = serde_json::from_slice(body)
        .map_err(|_| UbaaError::parse_error("SSO 验票响应不是有效 JSON"))?;
    if payload
        .pointer("/serviceResponse/authenticationFailure/code")
        .and_then(Value::as_str)
        == Some("INVALID_TICKET")
    {
        return Err(UbaaError::authentication_required("SSO 票据已经失效"));
    }
    let username = identifier(&payload["user"])?;
    let attributes = &payload["attributes"];
    let ids = attributes["employeeNumber"]
        .as_array()
        .ok_or_else(invalid_response)?;
    if ids.len() != 1 {
        return Err(invalid_response());
    }
    let school_id = identifier(&ids[0])?;
    let name = attributes["name"]
        .as_array()
        .filter(|items| items.len() == 1)
        .and_then(|items| items[0].as_str())
        .map(str::trim)
        .filter(|name| !name.is_empty())
        .map(str::to_owned);
    Ok(UserProfile {
        school_id: Some(school_id.to_owned()),
        username: Some(username.to_owned()),
        name,
        ..UserProfile::default()
    })
}

fn identifier(value: &Value) -> Result<&str> {
    value
        .as_str()
        .map(str::trim)
        .filter(|value| {
            !value.is_empty() && value.len() <= 128 && !value.chars().any(char::is_control)
        })
        .ok_or_else(invalid_response)
}

fn invalid_response() -> UbaaError {
    super::upstream_changed("SSO 未返回已证明的身份信息")
        .with_auth_reason(crate::error::AuthReason::IdentityResponseInvalid)
}

#[cfg(test)]
#[tokio::test]
async fn 仅网关登录跳转允许主会话恢复() {
    use crate::domain::ConnectionMode::{Direct, WebVpn};
    use crate::facade::testing::{FileSessionStore, FnTransport};
    for validate in [false, true] {
        for (mode, target, recover) in [
            (WebVpn, "/login", true),
            (WebVpn, "/login?next=other", false),
            (WebVpn, "/login#other", false),
            (WebVpn, "https://d.buaa.edu.cn/login", true),
            (Direct, "https://d.buaa.edu.cn/login", false),
            (WebVpn, "https://d.buaa.edu.cn/login/other", false),
            (WebVpn, "https://example.org/login", false),
        ] {
            let root = ubaa_test_support::test_temp_dir("sso_gateway").unwrap();
            let transport = FnTransport(move |request: HttpRequest| {
                if validate
                    && let Some(ticket) = crate::facade::testing::sso_fixture_ticket(&request)
                {
                    return Ok(ticket);
                }
                let mut response = HttpResponse::new(302, request.url, Vec::new());
                response
                    .headers
                    .insert("Location".into(), vec![target.into()]);
                Ok(response)
            });
            let mut runtime =
                ClientRuntime::new(mode, transport, FileSessionStore::new(&root).unwrap()).unwrap();
            let error = identity(&mut runtime).await.unwrap_err();
            assert_eq!(error.permits_primary_reauth(), recover);
            assert_eq!(
                error.code,
                if recover {
                    ErrorCode::AuthenticationRequired
                } else {
                    ErrorCode::UpstreamChanged
                }
            );
        }
    }
}
