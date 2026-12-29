//! 课堂签到查询、二维码生成与提交。
#![allow(clippy::missing_errors_doc)]

mod attendance;
pub(crate) use attendance::{get_attendance_courses, get_course_attendance};

#[path = "signin/qr.rs"]
mod qr;
#[path = "signin/scan.rs"]
mod scan;
pub(crate) use qr::{decode_qr_image, parse_scan_qr};
pub(crate) use scan::{PreparedScan, commit_scan_signin, prepare_scan_signin};

#[cfg(test)]
#[path = "signin/scan_tests.rs"]
mod scan_tests;

use serde::Deserialize;
use serde_json::Value;

use crate::domain::{ActionEligibility, ConnectionMode, SigninActionResult, SigninClass, SigninQr};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

const SIGNIN_ENTRY_URL: &str = "https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter";
const SIGNIN_LOGIN_URL: &str = "https://iclass.buaa.edu.cn:8347/app/user/login.action";
const SIGNIN_TODAY_URL: &str =
    "https://iclass.buaa.edu.cn:8347/app/course/get_stu_course_sched.action";
const REDIRECT_LIMIT: usize = 8;

pub(crate) use crate::internal::route_state::SigninCredential;

#[derive(Deserialize)]
struct LoginResponse {
    #[serde(rename = "STATUS")]
    status: Value,
    result: Option<LoginResult>,
}

#[derive(Deserialize)]
struct LoginResult {
    id: String,
    #[serde(default, rename = "sessionId")]
    session_id: Option<String>,
}

#[derive(Deserialize)]
struct Response<T> {
    #[serde(rename = "STATUS")]
    status: Value,
    result: Option<Vec<T>>,
}

#[derive(Deserialize)]
struct Row {
    id: String,
    #[serde(rename = "courseName")]
    course_name: String,
    #[serde(rename = "classBeginTime")]
    class_begin_time: String,
    #[serde(rename = "classEndTime")]
    class_end_time: String,
    #[serde(default, rename = "signStatus")]
    sign_status: Value,
}

/// 解析旧版 iClass 今日课程响应，不向调用方暴露上游包装字段。
pub fn parse_today(body: &str) -> Result<Vec<SigninClass>> {
    let rows = parse_rows(body.as_bytes(), "today_courses")?;
    Ok(rows.into_iter().map(map_row).collect())
}

fn parse_rows<T: serde::de::DeserializeOwned>(body: &[u8], stage: &'static str) -> Result<Vec<T>> {
    let response: Response<T> = serde_json::from_slice(body)
        .map_err(|cause| parse_error().with_json_error(&cause, body))?;
    if empty_result(&response.status) {
        return Ok(Vec::new());
    }
    if !success(&response.status) {
        return Err(
            UbaaError::upstream_unavailable("课堂签到服务返回了非成功状态")
                .with_diagnostic(stage, "business_status_rejected")
                .with_business_response(body, None, "STATUS"),
        );
    }
    response.result.ok_or_else(parse_error)
}

#[derive(Debug)]
pub(crate) struct TodayClasses {
    pub classes: Vec<SigninClass>,
    pub complete: bool,
}

/// 使用当前路线查询今日课堂签到状态。
pub(crate) async fn get_today(runtime: &mut crate::runtime::ClientRuntime) -> Result<TodayClasses> {
    let today = crate::time::shanghai_now(runtime.now()).date_naive();
    let request_date = today.format("%Y%m%d").to_string();
    for attempt in 0..2 {
        super::require_session(runtime)?;
        let (credential, fresh) = current_credential(runtime).await?;
        let expected = runtime.url(SIGNIN_TODAY_URL)?;
        let request = build_today_request(
            &expected,
            &credential.user_id,
            &credential.session_id,
            &request_date,
        )?;
        let response = runtime.request(request).await?;
        super::http::check_primary_auth(runtime, &response, &expected)?;
        if response.status != 200 {
            return Err(upstream_error("每日课程查询服务暂时不可用"));
        }
        let error = match parse_today(&super::body(&response)) {
            Ok(classes) => {
                return Ok(TodayClasses {
                    classes,
                    complete: true,
                });
            }
            Err(error) => error.with_http_status(response.status),
        };
        if error.code != ErrorCode::UpstreamUnavailable {
            return Err(error);
        }
        // 排课异常不表示凭据失效，先恢复排课，避免作废并发准备的扫码签名。
        match attendance::recover_today(runtime, &credential, today, &request_date).await {
            Ok(recovered) => return Ok(recovered),
            Err(_) if !fresh && attempt == 0 => {
                runtime
                    .feature_state()
                    .signin
                    .clear_credential_if_matches(&credential);
            }
            Err(failure) if attendance::is_lookup_failure(&failure) => return Err(error),
            Err(failure) => return Err(failure),
        }
    }
    unreachable!("第二次查询直接返回结果")
}

/// 只读复核唯一课程安排及其当前签到资格。
pub(crate) async fn preflight_signin(
    runtime: &mut crate::runtime::ClientRuntime,
    course_id: &str,
) -> Result<SigninClass> {
    validate_course_id(course_id)?;
    let matches = get_today(runtime)
        .await?
        .classes
        .into_iter()
        .filter(|class| class.signin_target.as_deref() == Some(course_id))
        .collect::<Vec<_>>();
    let [class] = matches.as_slice() else {
        return if matches.is_empty() {
            Err(unavailable("今日课程目标已变化，请刷新后重新准备"))
        } else {
            Err(upstream_error("今日课程响应包含重复课程安排标识"))
        };
    };
    match class.signin_eligibility {
        ActionEligibility::Allowed => Ok(class.clone()),
        ActionEligibility::Denied => Err(unavailable("该课程当前不可重复上课")),
        ActionEligibility::Unknown => Err(upstream_error("每日课程资格缺少必要字段")),
    }
}

pub(crate) async fn perform_signin_impl(
    runtime: &mut crate::runtime::ClientRuntime,
    course_id: &str,
) -> Result<SigninActionResult> {
    preflight_signin(runtime, course_id).await?;
    let (credential, _) = current_credential(runtime).await?;
    let url = build_auto_signin_url(runtime.mode())?;
    let response = submit_signin(runtime, url, &credential, course_id).await?;
    if response.status != 200 || final_url_is_authentication(&response.final_url) {
        return Err(write_outcome_unknown());
    }
    parse_action_response(&response.body)
}

/// 使用当前路线取时，生成扫码客户端可直接打开的地址。
pub(crate) async fn get_qr(
    runtime: &mut crate::runtime::ClientRuntime,
    course_id: &str,
    offset_ms: u32,
) -> Result<SigninQr> {
    validate_course_id(course_id)?;
    if offset_ms > 60_000 {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "上课二维码时间偏移不能超过 60 秒",
        ));
    }
    super::require_session(runtime)?;
    let timestamp = qr_timestamp(&get_timestamp(runtime).await?, offset_ms)?;
    let content = build_signin_url(ConnectionMode::Direct, course_id, &timestamp.to_string())?;
    Ok(SigninQr { content, timestamp })
}

async fn get_timestamp(runtime: &mut crate::runtime::ClientRuntime) -> Result<Vec<u8>> {
    let timestamp_url = signin_checkin_url(
        runtime.mode(),
        "app/common/get_timestamp.action",
        "app/common/get_timestamp.action",
    )?;
    let timestamp = runtime.request(HttpRequest::get(&timestamp_url)).await?;
    super::http::check_primary_auth(runtime, &timestamp, &timestamp_url)?;
    if timestamp.status != 200 {
        return Err(upstream_error("无法获取每日课程时间戳"));
    }
    Ok(timestamp.body)
}

fn qr_timestamp(body: &[u8], offset_ms: u32) -> Result<i64> {
    parse_timestamp(body)
        .map_err(|mut error| {
            error.code = ErrorCode::ParseError;
            error.kind = ErrorKind::Parse;
            error
        })?
        .parse::<i64>()
        .ok()
        .and_then(|timestamp| timestamp.checked_add(i64::from(offset_ms)))
        .ok_or_else(|| UbaaError::parse_error("上课二维码时间戳不是有效的毫秒整数"))
}

fn signin_checkin_url(
    mode: crate::domain::ConnectionMode,
    direct_path: &str,
    webvpn_path: &str,
) -> Result<String> {
    let upstream_url = match mode {
        crate::domain::ConnectionMode::WebVpn => {
            format!("https://iclass.buaa.edu.cn:8347/{webvpn_path}")
        }
        crate::domain::ConnectionMode::Direct => {
            format!("http://iclass.buaa.edu.cn:8081/{direct_path}")
        }
    };
    match mode {
        crate::domain::ConnectionMode::Direct => Ok(upstream_url),
        crate::domain::ConnectionMode::WebVpn => crate::connection::to_webvpn_url(&upstream_url),
    }
}

fn build_signin_url(
    mode: crate::domain::ConnectionMode,
    course_id: &str,
    timestamp: &str,
) -> Result<String> {
    let base_url = signin_checkin_url(
        mode,
        "eschool/app/course/stu_scan_sign.action",
        "app/course/stu_scan_sign.action",
    )?;
    let mut url = url::Url::parse(&base_url).map_err(|_| invalid_url())?;
    url.query_pairs_mut()
        .append_pair("courseSchedId", course_id)
        .append_pair("timestamp", timestamp);
    Ok(url.to_string())
}

fn build_auto_signin_url(mode: ConnectionMode) -> Result<String> {
    let upstream = "https://iclass.buaa.edu.cn:8181/app/course/stu_auto_sign.action";
    match mode {
        ConnectionMode::Direct => Ok(upstream.to_owned()),
        ConnectionMode::WebVpn => crate::connection::to_webvpn_url(upstream),
    }
}

fn build_signin_form(user_id: &str, course_id: &str) -> Vec<(&'static str, String)> {
    vec![
        ("id", user_id.into()),
        ("courseSchedId", course_id.into()),
        ("routerInfo", "02:00:00:00:00:00".into()),
        ("longitude", "0".into()),
        ("latitude", "0".into()),
        ("machineInfo", "Android".into()),
    ]
}

async fn submit_signin(
    runtime: &mut crate::runtime::ClientRuntime,
    url: String,
    credential: &SigninCredential,
    course_id: &str,
) -> Result<crate::ports::HttpResponse> {
    super::require_session(runtime)?;
    let body = url::form_urlencoded::Serializer::new(String::new())
        .extend_pairs(build_signin_form(&credential.user_id, course_id))
        .finish()
        .into_bytes();
    let mut request = HttpRequest::post(url, body);
    request.headers.insert(
        "Content-Type".into(),
        "application/x-www-form-urlencoded".into(),
    );
    request
        .headers
        .insert("sessionId".into(), credential.session_id.clone());
    runtime.request_non_idempotent(request).await
}

fn parse_action_response(body: &[u8]) -> Result<SigninActionResult> {
    let value: Value = serde_json::from_slice(body)
        .map_err(|cause| write_outcome_unknown().with_json_error(&cause, body))?;
    let object = value.as_object().ok_or_else(|| write_outcome_unknown())?;
    let status = object
        .get("STATUS")
        .and_then(action_status)
        .ok_or_else(|| write_outcome_unknown())?;
    let success = if matches!(status, 0 | 200) {
        match object
            .get("result")
            .and_then(Value::as_object)
            .and_then(|result| result.get("stuSignStatus"))
            .and_then(integer_value)
            .ok_or_else(|| write_outcome_unknown())?
        {
            1 => true,
            0 => false,
            _ => return Err(write_outcome_unknown()),
        }
    } else {
        false
    };
    Ok(SigninActionResult {
        code: if success { 200 } else { 400 },
        success,
        message: if success {
            "上课成功"
        } else {
            "上课未完成"
        }
        .to_owned(),
    })
}

fn action_status(value: &Value) -> Option<i64> {
    if value.as_str() == Some("success") {
        Some(0)
    } else {
        integer_value(value)
    }
}

fn final_url_is_authentication(value: &str) -> bool {
    // 写已发送，无法验证落点时不能因成功 JSON 误报成功。
    let Ok(direct) = crate::connection::from_webvpn_url(value) else {
        return true;
    };
    let Ok(url) = url::Url::parse(&direct) else {
        return true;
    };
    url.host_str().is_some_and(|host| {
        host.eq_ignore_ascii_case("sso.buaa.edu.cn") || host.eq_ignore_ascii_case("d.buaa.edu.cn")
    })
}

fn parse_timestamp(body: &[u8]) -> Result<String> {
    let value: Value = serde_json::from_slice(body).map_err(|cause| {
        upstream_error("每日课程时间戳响应格式无效").with_json_error(&cause, body)
    })?;
    value
        .get("timestamp")
        .and_then(|value| match value {
            Value::String(text) => Some(text.trim().to_owned()),
            Value::Number(number) if number.is_i64() || number.is_u64() => Some(number.to_string()),
            _ => None,
        })
        .filter(|value| !value.is_empty())
        .ok_or_else(|| upstream_error("每日课程时间戳为空"))
}

fn build_today_request(
    base_url: &str,
    user_id: &str,
    session_id: &str,
    date: &str,
) -> Result<HttpRequest> {
    let mut url = url::Url::parse(base_url).map_err(|_| invalid_url())?;
    url.query_pairs_mut()
        .append_pair("id", user_id)
        .append_pair("dateStr", date);
    let mut request = HttpRequest::get(url.to_string());
    request
        .headers
        .insert("sessionId".into(), session_id.to_owned());
    Ok(request)
}

async fn current_credential(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<(SigninCredential, bool)> {
    let state = runtime.feature_state();
    if let Some(credential) = state.signin.credential() {
        return Ok((credential, false));
    }
    let _guard = state.signin.login_guard().await;
    if let Some(credential) = state.signin.credential() {
        return Ok((credential, true));
    }
    let generation = state.signin.generation();
    let credential = login(runtime).await?;
    if !state
        .signin
        .store_credential(generation, credential.clone())
    {
        return Err(UbaaError::new(
            ErrorCode::InternalError,
            ErrorKind::Internal,
            true,
            "每日课程业务会话在登录期间已失效",
        ));
    }
    Ok((credential, true))
}

async fn login(runtime: &mut crate::runtime::ClientRuntime) -> Result<SigninCredential> {
    let login_name = resolve_login_name(runtime).await?;
    let mut url = url::Url::parse(&runtime.url(SIGNIN_LOGIN_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut()
        .append_pair("password", "")
        .append_pair("phone", &login_name)
        .append_pair("userLevel", "1")
        .append_pair("verificationType", "2")
        .append_pair("verificationUrl", "");
    let response = runtime.request(HttpRequest::get(url.as_str())).await?;
    super::http::check_primary_auth(runtime, &response, url.as_str())?;
    if response.status != 200 {
        return Err(upstream_error("无法建立每日课程业务会话"));
    }
    parse_login_credential(&response.body)
}

fn parse_login_credential(body: &[u8]) -> Result<SigninCredential> {
    let response: LoginResponse = serde_json::from_slice(body).map_err(|cause| {
        upstream_error("每日课程登录响应格式无效").with_json_error(&cause, body)
    })?;
    let result = response
        .result
        .filter(|_| success(&response.status))
        .ok_or_else(|| upstream_error("每日课程业务登录失败"))?;
    if result.id.trim().is_empty() {
        return Err(upstream_error("每日课程登录响应缺少会话字段"));
    }
    let session_id = result
        .session_id
        .map(|value| value.trim().to_owned())
        .filter(|value| !value.is_empty())
        .ok_or_else(|| upstream_error("每日课程登录响应缺少会话字段"))?;
    Ok(SigninCredential {
        user_id: result.id,
        session_id,
    })
}

async fn request_login_hop(
    runtime: &mut ClientRuntime,
    lane: &mut ClientRuntime,
    request: HttpRequest,
) -> Result<HttpResponse> {
    let response = lane.request(request).await;
    runtime
        .ctx
        .reached_domains
        .extend(std::mem::take(&mut lane.ctx.reached_domains));
    if let Some(domain) = lane.ctx.network_failure_domain.take() {
        runtime.ctx.network_failure_domain = Some(domain);
    }
    response
}

async fn resolve_login_name(runtime: &mut ClientRuntime) -> Result<String> {
    // 8346 的会话只能跳转一次，直连引导结束后丢弃该会话，SSO 仍在主会话中轮换。
    let mut lane = (runtime.mode() == ConnectionMode::Direct).then(|| {
        let mut lane =
            runtime.fork_with_cookie_filter(|cookie| !crate::runtime::is_iclass_cookie(cookie));
        lane.ctx.cancellation = runtime.ctx.cancellation.clone();
        lane
    });
    'login: for attempt in 0..2 {
        let mut direct_url = url::Url::parse(SIGNIN_ENTRY_URL).map_err(|_| invalid_url())?;
        for _ in 0..REDIRECT_LIMIT {
            if let Some(login_name) = login_name_from_url(&direct_url) {
                return Ok(login_name);
            }
            let request_url = runtime.url(direct_url.as_str())?;
            let request = HttpRequest::get(&request_url);
            let is_sso = direct_url
                .host_str()
                .is_some_and(|host| host.eq_ignore_ascii_case("sso.buaa.edu.cn"));
            let response = match &mut lane {
                Some(lane) if !is_sso => request_login_hop(runtime, lane, request).await?,
                _ => runtime.request(request).await?,
            };
            super::http::check_primary_auth(runtime, &response, &request_url)?;
            let final_url = crate::connection::business_redirect_target(&response.final_url, "")?;
            ensure_login_host(&final_url)?;
            if let Some(login_name) = login_name_from_url(&final_url) {
                return Ok(login_name);
            }
            let Some(location) = response.header_first("location") else {
                if runtime.mode() == ConnectionMode::WebVpn
                    && attempt == 0
                    && response.status == 200
                    && crate::connection::is_valid_auth_target(
                        &final_url,
                        &["iclass.buaa.edu.cn"],
                        true,
                        &[8346],
                    )
                {
                    // 取时使网关用 8347 会话覆盖已用过的 8346 会话。
                    get_timestamp(runtime).await?;
                    continue 'login;
                }
                return Err(upstream_error("每日课程登录跳转缺少目标地址"));
            };
            direct_url =
                crate::connection::business_redirect_target(&response.final_url, location)?;
            ensure_login_host(&direct_url)?;
        }
        return Err(upstream_error("每日课程登录跳转次数超过限制"));
    }
    unreachable!("第二次引导不再取时重试")
}

fn login_name_from_url(url: &url::Url) -> Option<String> {
    url.query_pairs()
        .find(|(key, _)| key.eq_ignore_ascii_case("loginName"))
        .map(|(_, value)| value.into_owned())
        .filter(|value| !value.trim().is_empty())
}

fn ensure_login_host(url: &url::Url) -> Result<()> {
    if crate::connection::is_valid_auth_target(url, &["iclass.buaa.edu.cn"], true, &[8346, 8347])
        || crate::connection::is_valid_auth_target(url, &["sso.buaa.edu.cn"], true, &[])
    {
        Ok(())
    } else {
        Err(upstream_error("每日课程登录跳转到未允许的主机"))
    }
}

#[track_caller]
fn invalid_url() -> UbaaError {
    upstream_error("每日课程服务地址无效")
}

#[track_caller]
fn upstream_error(message: &'static str) -> UbaaError {
    UbaaError::upstream_changed(message)
}

fn validate_course_id(course_id: &str) -> Result<()> {
    if course_id.trim().is_empty() {
        return Err(UbaaError::new(
            ErrorCode::InvalidInput,
            ErrorKind::Input,
            false,
            "课程编号不能为空",
        ));
    }
    Ok(())
}

#[track_caller]
fn unavailable(message: &'static str) -> UbaaError {
    UbaaError::new(ErrorCode::InvalidInput, ErrorKind::Input, true, message)
}

#[track_caller]
fn write_outcome_unknown() -> UbaaError {
    UbaaError::new(
        ErrorCode::OutcomeUnknown,
        ErrorKind::Upstream,
        false,
        "上课结果未知，请刷新今日状态后再决定是否重试",
    )
}

fn success(value: &Value) -> bool {
    matches!(value, Value::Number(number) if number.as_i64() == Some(0) || number.as_i64() == Some(200))
        || matches!(value, Value::String(text) if matches!(text.as_str(), "0" | "200" | "success"))
}

fn integer_value(value: &Value) -> Option<i64> {
    value
        .as_i64()
        .or_else(|| value.as_str().and_then(|text| text.parse().ok()))
}

fn empty_result(value: &Value) -> bool {
    matches!(value, Value::Number(number) if number.as_i64() == Some(2))
        || matches!(value, Value::String(text) if text == "2")
}

fn sign_status(value: &Value) -> Option<i32> {
    integer_value(value).and_then(|status| i32::try_from(status).ok())
}

fn map_row(row: Row) -> SigninClass {
    let sign_status = sign_status(&row.sign_status);
    let signin_target = (!row.id.trim().is_empty()).then(|| row.id.clone());
    let signin_eligibility = match (signin_target.as_ref(), sign_status) {
        (Some(_), Some(0)) => ActionEligibility::Allowed,
        (Some(_), Some(1)) => ActionEligibility::Denied,
        _ => ActionEligibility::Unknown,
    };
    SigninClass {
        course_id: row.id,
        course_name: row.course_name,
        class_begin_time: row.class_begin_time,
        class_end_time: row.class_end_time,
        sign_status,
        signin_eligibility,
        signin_target,
    }
}

#[track_caller]
fn parse_error() -> UbaaError {
    UbaaError::new(
        ErrorCode::ParseError,
        ErrorKind::Parse,
        false,
        "每日课程响应格式无效",
    )
}

#[cfg(test)]
mod contract_tests;

#[cfg(test)]
mod tests {
    use super::{
        build_auto_signin_url, build_signin_form, build_signin_url, build_today_request,
        final_url_is_authentication, integer_value, parse_login_credential, parse_timestamp,
        signin_checkin_url,
    };

    #[test]
    fn 成功签到缺结果与协议合法空列表可区分() {
        assert!(super::parse_today(r#"{"STATUS":200}"#).is_err());
        assert_eq!(
            super::parse_today(r#"{"STATUS":200,"result":[]}"#).unwrap(),
            []
        );
        assert_eq!(super::parse_today(r#"{"STATUS":2}"#).unwrap(), []);
    }

    #[test]
    fn 签到二维码时间戳必须是可加偏移的整数() {
        for body in [
            br#"{"timestamp":1700000000000}"#.as_slice(),
            br#"{"timestamp":" 1700000000000 "}"#,
        ] {
            assert_eq!(super::qr_timestamp(body, 2_000).unwrap(), 1_700_000_002_000);
        }
        for body in [
            br#"{"timestamp":"invalid"}"#.as_slice(),
            br#"{"timestamp":1.5}"#,
            br#"{"timestamp":9223372036854775807}"#,
        ] {
            assert_eq!(
                super::qr_timestamp(body, 1).unwrap_err().code,
                crate::error::ErrorCode::ParseError,
            );
        }
    }

    #[test]
    fn 直连与webvpn签到地址生成对齐冻结旧版() {
        let direct_ts = signin_checkin_url(
            crate::domain::ConnectionMode::Direct,
            "app/common/get_timestamp.action",
            "app/common/get_timestamp.action",
        )
        .expect("直连时间戳地址应可构造");
        assert_eq!(
            direct_ts,
            "http://iclass.buaa.edu.cn:8081/app/common/get_timestamp.action"
        );

        let direct_sign = build_signin_url(
            crate::domain::ConnectionMode::Direct,
            "course-123",
            "1700000000000",
        )
        .expect("直连上课提交地址应可构造");
        assert_eq!(
            direct_sign,
            "http://iclass.buaa.edu.cn:8081/eschool/app/course/stu_scan_sign.action?courseSchedId=course-123&timestamp=1700000000000"
        );

        let vpn_ts = signin_checkin_url(
            crate::domain::ConnectionMode::WebVpn,
            "app/common/get_timestamp.action",
            "app/common/get_timestamp.action",
        )
        .expect("WebVPN 时间戳地址应可构造");
        let vpn_ts_direct =
            crate::connection::from_webvpn_url(&vpn_ts).expect("WebVPN 应可反向解码");
        assert_eq!(
            vpn_ts_direct,
            "https://iclass.buaa.edu.cn:8347/app/common/get_timestamp.action"
        );

        let vpn_sign = build_signin_url(
            crate::domain::ConnectionMode::WebVpn,
            "course-123",
            "1700000000000",
        )
        .expect("WebVPN 上课提交地址应可构造");
        let vpn_sign_direct =
            crate::connection::from_webvpn_url(&vpn_sign).expect("WebVPN 应可反向解码");
        assert_eq!(
            vpn_sign_direct,
            "https://iclass.buaa.edu.cn:8347/app/course/stu_scan_sign.action?courseSchedId=course-123&timestamp=1700000000000"
        );
        assert!(!vpn_sign_direct.contains("eschool"));
    }

    #[test]
    fn 今日查询请求匹配冻结方法和会话头() {
        let request = build_today_request(
            "https://iclass.buaa.edu.cn:8347/app/course/get_stu_course_sched.action",
            "student-safe",
            "session-safe",
            "20260829",
        )
        .expect("今日查询请求应可构造");
        assert_eq!(request.method, crate::ports::HttpMethod::Get);
        assert_eq!(
            request.headers.get("sessionId").map(String::as_str),
            Some("session-safe")
        );
        assert!(!request.headers.contains_key("Sessionid"));
        let url = url::Url::parse(&request.url).expect("请求 URL 应有效");
        assert_eq!(
            url.query_pairs().find(|(k, _)| k == "id").unwrap().1,
            "student-safe"
        );
        assert_eq!(
            url.query_pairs().find(|(k, _)| k == "dateStr").unwrap().1,
            "20260829"
        );
    }

    #[test]
    fn 时间戳读取冻结的_json字段() {
        assert_eq!(
            parse_timestamp(br#"{"timestamp":"1700000000000"}"#).unwrap(),
            "1700000000000"
        );
        assert!(parse_timestamp(br"1700000000000").is_err());
    }

    #[test]
    fn stu_auto_sign提交使用8181且不带查询串() {
        let direct = build_auto_signin_url(crate::domain::ConnectionMode::Direct)
            .expect("直连提交地址应可构造");
        assert_eq!(
            direct,
            "https://iclass.buaa.edu.cn:8181/app/course/stu_auto_sign.action"
        );
        let webvpn = build_auto_signin_url(crate::domain::ConnectionMode::WebVpn)
            .expect("WebVPN 提交地址应可构造");
        assert_eq!(
            crate::connection::from_webvpn_url(&webvpn).expect("WebVPN 地址应可反向解码"),
            direct
        );
    }

    #[test]
    fn stu_auto_sign表单包含六个固定字段() {
        assert_eq!(
            build_signin_form("user-safe", "schedule-safe"),
            vec![
                ("id", "user-safe".to_owned()),
                ("courseSchedId", "schedule-safe".to_owned()),
                ("routerInfo", "02:00:00:00:00:00".to_owned()),
                ("longitude", "0".to_owned()),
                ("latitude", "0".to_owned()),
                ("machineInfo", "Android".to_owned()),
            ]
        );
    }

    #[test]
    fn 签到结果把所有_sso_落点判定为认证失效以防止误报成功() {
        assert!(final_url_is_authentication("not a URL"));
        assert!(final_url_is_authentication(
            "https://d.buaa.edu.cn/wengine-vpn/cookie"
        ));
        assert!(final_url_is_authentication(
            "https://sso.buaa.edu.cn/login?execution=fixture"
        ));
        assert!(final_url_is_authentication(
            "https://user@sso.buaa.edu.cn/login"
        ));
        assert!(final_url_is_authentication(
            "https://sso.buaa.edu.cn:8443/login"
        ));
        assert!(!final_url_is_authentication(
            "https://sso.buaa.edu.cn.evil.example/login"
        ));
        assert!(!final_url_is_authentication(
            "https://iclass.buaa.edu.cn/login"
        ));
    }

    #[test]
    fn 登录响应包含会话标识时优先使用服务端会话() {
        let credential = parse_login_credential(
            r#"{"STATUS":"0","result":{"id":"user-1","sessionId":"session-1"}}"#.as_bytes(),
        )
        .expect("包含会话标识的响应应可解析");
        assert_eq!(credential.user_id, "user-1");
        assert_eq!(credential.session_id, "session-1");
    }

    #[test]
    fn 状态二表示今日没有课程() {
        let classes = super::parse_today(r#"{"STATUS":"2"}"#).expect("空课程状态应成功");
        assert_eq!(classes.len(), 0);
    }

    #[test]
    fn 签到写响应的数字字符串状态保持兼容() {
        assert_eq!(integer_value(&serde_json::json!("200")), Some(200));
        assert_eq!(integer_value(&serde_json::json!("1")), Some(1));
    }
}

#[cfg(test)]
mod diagnostic_tests {
    #[test]
    fn 签到业务失败保留状态和阶段() {
        let error = super::parse_today(r#"{"STATUS":"401","message":"合成会话失效"}"#).unwrap_err();
        assert_eq!(error.diagnostic().upstream_code, Some(401));
        assert_eq!(error.diagnostic().stage.as_deref(), Some("today_courses"));
    }
}
