//! SPOC CAS 引导、路线约束与业务凭据重试。

use crate::session::business_cache::{BusinessMaterial, BusinessScope};
use std::future::Future;
use std::pin::Pin;

use super::SpocCredential;
use super::parser::{parse_optional_envelope, resolve_role_code, spoc_auth_error};

/// 不跟随重定向的 CAS 令牌引导地址。
pub const CAS_URL: &str = "https://spoc.buaa.edu.cn/spocnewht/cas";
/// CAS 角色/令牌激活地址。
pub const CAS_LOGIN_URL: &str = "https://spoc.buaa.edu.cn/spocnewht/sys/casLogin";

async fn login(
    runtime: &mut crate::runtime::ClientRuntime,
) -> crate::error::Result<SpocCredential> {
    let token = fetch_login_token(runtime).await?;
    let token_header = format!("Inco-{token}");
    let cas = crate::features::post_json(
        runtime,
        runtime.url(CAS_LOGIN_URL)?,
        serde_json::json!({ "token": &token })
            .to_string()
            .into_bytes(),
        &[
            ("X-Requested-With", "XMLHttpRequest"),
            ("Token", &token_header),
        ],
    )
    .await?;
    check_business_response(runtime, &cas)?;
    let content: serde_json::Value = parse_optional_envelope(&crate::features::body(&cas))
        .map_err(|error| error.with_http_status(cas.status))?
        .ok_or_else(|| spoc_auth_error())?;
    let role = resolve_role_code(&content).ok_or_else(|| spoc_auth_error())?;
    Ok(SpocCredential::new(token, role))
}

fn cached_spoc(
    state: &crate::internal::route_state::RouteFeatureState,
    now: std::time::SystemTime,
) -> Option<SpocCredential> {
    match crate::runtime::now_seconds_at(now) {
        Ok(ts) => state.spoc.credential_at(ts).filter(|credential| {
            if credential.is_jwt_expired_at(ts) {
                state.spoc.clear_credential_if_matches(credential);
                false
            } else {
                true
            }
        }),
        Err(_) => state.spoc.credential(),
    }
}

async fn ensure_credential(
    runtime: &mut crate::runtime::ClientRuntime,
    force_refresh: bool,
) -> crate::error::Result<(SpocCredential, bool)> {
    let state = runtime.feature_state();
    if !force_refresh && let Some(credential) = cached_spoc(&state, runtime.now()) {
        return Ok((credential, true));
    }
    let _guard = state.spoc.login_guard().await;
    if force_refresh {
        state.spoc.clear_credential();
    } else if let Some(credential) = cached_spoc(&state, runtime.now()) {
        return Ok((credential, true));
    }
    let generation = state.spoc.generation();
    let credential = login(runtime).await?;
    let stored = match (
        crate::runtime::now_seconds_at(runtime.now()).ok(),
        BusinessScope::Spoc.ttl_seconds(),
    ) {
        (Some(issued_at), Some(ttl)) => state.spoc.store_credential_with_lease(
            generation,
            credential.clone(),
            issued_at,
            credential.effective_expires_at(issued_at, ttl),
        ),
        _ => state.spoc.store_credential(generation, credential.clone()),
    };
    stored
        .then_some((credential, false))
        .ok_or_else(spoc_auth_error)
}

type SpocOperationFuture<'a, T> =
    Pin<Box<dyn Future<Output = crate::error::Result<T>> + Send + 'a>>;

pub(super) async fn with_spoc_auth_retry<T, F>(
    runtime: &mut crate::runtime::ClientRuntime,
    mut operation: F,
) -> crate::error::Result<T>
where
    T: Send,
    F: for<'a> FnMut(
            &'a mut crate::runtime::ClientRuntime,
            &'a SpocCredential,
        ) -> SpocOperationFuture<'a, T>
        + Send,
{
    crate::features::require_session(runtime)?;
    let (credential, from_cache) = ensure_credential(runtime, false).await?;
    let stamp = runtime.business_rejection_stamp();
    match operation(runtime, &credential).await {
        Err(error) if should_refresh_spoc_credential(&error, from_cache) => {
            runtime.reject_business_material(
                stamp,
                BusinessScope::Spoc,
                BusinessMaterial::Spoc(credential.clone()),
            );
            runtime
                .feature_state()
                .spoc
                .clear_credential_if_matches(&credential);
            let (credential, _) = ensure_credential(runtime, true).await?;
            let stamp = runtime.business_rejection_stamp();
            let result = operation(runtime, &credential).await;
            if result.as_ref().is_err_and(|error| {
                is_authentication_error(error) && !error.is_main_session_invalidated()
            }) {
                runtime.reject_business_material(
                    stamp,
                    BusinessScope::Spoc,
                    BusinessMaterial::Spoc(credential.clone()),
                );
                runtime
                    .feature_state()
                    .spoc
                    .clear_credential_if_matches(&credential);
            }
            result
        }
        result => result,
    }
}

pub(super) async fn resolve_required_spoc_result<T>(
    runtime: &mut crate::runtime::ClientRuntime,
    result: crate::error::Result<T>,
) -> crate::error::Result<T> {
    match result {
        Err(error) if is_authentication_error(&error) && !error.is_main_session_invalidated() => {
            if !runtime.has_local_session() {
                return Err(error);
            }
            resolve_spoc_business_authentication_failure(runtime).await
        }
        result => result,
    }
}

async fn resolve_spoc_business_authentication_failure<T>(
    runtime: &mut crate::runtime::ClientRuntime,
) -> crate::error::Result<T> {
    let mut preserve_primary_workflow = || {};
    match crate::features::user::validate_status(runtime, &mut preserve_primary_workflow).await {
        Err(error)
            if is_authentication_error(&error)
                || error.code == crate::error::ErrorCode::UpdateRequired =>
        {
            Err(error)
        }
        Ok(_) | Err(_) => Err(spoc_business_authentication_error()),
    }
}

async fn fetch_login_token(
    runtime: &mut crate::runtime::ClientRuntime,
) -> crate::error::Result<String> {
    let mut current = runtime.url(CAS_URL)?;
    for _ in 0..8 {
        if let Some(token) = extract_login_token(&current, runtime.mode()) {
            return Ok(token);
        }
        let response = crate::features::get_with_headers(runtime, current.clone(), &[]).await?;
        if let Some(token) = extract_login_token(&response.final_url, runtime.mode()) {
            return Ok(token);
        }
        check_gateway_redirect(runtime, &response)?;
        if response.status == 401 {
            return Err(spoc_auth_error());
        }
        if !(300..400).contains(&response.status) {
            crate::features::check_response(&response, "spoc")?;
            return Err(spoc_auth_error());
        }
        let location = response
            .header_first("location")
            .ok_or_else(|| spoc_auth_error())?;
        if let Some(token) = extract_login_token(location, runtime.mode()) {
            return Ok(token);
        }
        current = resolve_login_redirect(&response.final_url, location, runtime.mode())?;
    }
    Err(spoc_auth_error())
}

fn resolve_login_redirect(
    current: &str,
    location: &str,
    mode: crate::domain::ConnectionMode,
) -> crate::error::Result<String> {
    let routed_base = url::Url::parse(current).map_err(|_| spoc_auth_error())?;
    let routed_target = if location.starts_with("//") {
        url::Url::parse(&format!("{}:{location}", routed_base.scheme()))
            .map_err(|_| spoc_auth_error())?
    } else {
        routed_base.join(location).map_err(|_| spoc_auth_error())?
    };
    let routed_is_gateway = routed_target
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn"));
    if routed_is_gateway
        && (mode == crate::domain::ConnectionMode::Direct
            || !crate::connection::is_valid_webvpn_gateway(&routed_target))
    {
        return Err(spoc_auth_error());
    }
    let direct = crate::connection::from_webvpn_url(routed_target.as_str())
        .map_err(|_| spoc_auth_error())?;
    let direct_target = url::Url::parse(&direct).map_err(|_| spoc_auth_error())?;
    if !crate::connection::is_valid_auth_target(
        &direct_target,
        &["spoc.buaa.edu.cn", "sso.buaa.edu.cn"],
        true,
        &[],
    ) {
        return Err(spoc_auth_error());
    }
    if mode == crate::domain::ConnectionMode::WebVpn {
        if routed_is_gateway {
            Ok(routed_target.to_string())
        } else {
            crate::connection::to_webvpn_url(direct_target.as_str()).map_err(|_| spoc_auth_error())
        }
    } else {
        Ok(direct_target.to_string())
    }
}

#[track_caller]
fn spoc_business_authentication_error() -> crate::error::UbaaError {
    crate::error::UbaaError::new(
        crate::error::ErrorCode::UpstreamUnavailable,
        crate::error::ErrorKind::Upstream,
        true,
        "SPOC 业务认证失败，但未明确要求使主会话失效",
    )
}

fn is_authentication_error(error: &crate::error::UbaaError) -> bool {
    error.code == crate::error::ErrorCode::AuthenticationRequired
}

fn should_refresh_spoc_credential(error: &crate::error::UbaaError, from_cache: bool) -> bool {
    (is_authentication_error(error) && !error.is_main_session_invalidated())
        || (from_cache && is_ambiguous_spoc_server_error(error))
}

fn is_ambiguous_spoc_server_error(error: &crate::error::UbaaError) -> bool {
    let diag = error.diagnostic();
    error.code == crate::error::ErrorCode::UpstreamUnavailable
        && diag.status == Some(500)
        && diag.response_kind.as_deref() == Some("json_object")
}

fn check_gateway_redirect(
    runtime: &crate::runtime::ClientRuntime,
    response: &crate::ports::HttpResponse,
) -> crate::error::Result<()> {
    if crate::features::http::is_webvpn_gateway_login_redirect(
        runtime,
        response,
        &response.final_url,
    ) && url::Url::parse(&response.final_url)
        .is_ok_and(|url| crate::connection::is_valid_webvpn_gateway(&url))
    {
        return Err(
            crate::error::UbaaError::authentication_required("WebVPN 网关会话需要恢复")
                .with_main_session_invalidated()
                .with_diagnostic("authentication", "gateway_session_required")
                .with_http_status(response.status),
        );
    }
    Ok(())
}

#[track_caller]
pub(super) fn check_business_response(
    runtime: &crate::runtime::ClientRuntime,
    response: &crate::ports::HttpResponse,
) -> crate::error::Result<()> {
    check_gateway_redirect(runtime, response)?;
    if crate::connection::response_location_targets_sso(response) {
        return Err(spoc_auth_error());
    }
    crate::features::check_response(response, "spoc")
}

pub(super) fn extract_login_token(
    candidate: &str,
    mode: crate::domain::ConnectionMode,
) -> Option<String> {
    let raw = url::Url::parse(candidate).ok()?;
    let raw_is_gateway = raw
        .host_str()
        .is_some_and(|host| host.eq_ignore_ascii_case("d.buaa.edu.cn"));
    if (mode == crate::domain::ConnectionMode::Direct && raw_is_gateway)
        || (mode == crate::domain::ConnectionMode::WebVpn && !raw_is_gateway)
    {
        return None;
    }
    if raw_is_gateway && !crate::connection::is_valid_webvpn_gateway(&raw) {
        return None;
    }
    let direct = crate::connection::from_webvpn_url(candidate).ok()?;
    let parsed = url::Url::parse(&direct).ok()?;
    if !crate::connection::is_valid_auth_target(&parsed, &["spoc.buaa.edu.cn"], true, &[])
        || parsed.path() != "/spocnew/cas"
    {
        return None;
    }
    parsed
        .query_pairs()
        .find(|(key, _)| key == "token")
        .map(|(_, value)| value.into_owned())
        .filter(|value| !value.trim().is_empty())
}
