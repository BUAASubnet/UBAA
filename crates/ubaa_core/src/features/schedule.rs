//! 有证据支持的本科课表和考试解析器。
#![allow(
    clippy::missing_errors_doc,
    clippy::cast_possible_wrap,
    clippy::bool_to_int_with_if
)]

use serde::Deserialize;
use std::time::Duration;

mod access;
mod graduate;
pub(crate) use access::{
    fetch_graduate_semester_for_import, get_terms, get_today, get_week, get_week_for_import,
    get_weeks, get_weeks_for_import,
};

use crate::domain::{Exam, ExamArrangement, Term, TodayClass, Week, WeeklySchedule};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::runtime::ClientRuntime;
use crate::session::business_cache::BusinessScope;
use crate::time::RealTimestamp;

const BYXT_PORTAL_LEASE: Duration = Duration::from_mins(5);

/// 冻结本地实现中观察到的学期地址。
pub const TERMS_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/schoolCalendars.do";
/// 教学周地址。
pub const WEEKS_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/getTermWeeks.do";
/// 周课表地址。
pub const WEEK_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/getMyScheduleDetail.do";
/// 今日课表地址。
pub const TODAY_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/teachingSchedule/detail.do";
/// 考试地址。
pub const EXAM_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/student/exams.do";
/// 本科教务门户身份探测地址。
pub const CURRENT_USER_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/api/home/currentUser.do";
/// 固定 `buaa-api` 参考中的 AAS 专用 CAS 激活地址。
pub const AAS_LOGIN_URL: &str = "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbyxt.buaa.edu.cn%2Fjwapp%2Fsys%2Fhomeapp%2Findex.do%3FcontextPath%3D%2Fjwapp";
/// CAS 激活成功后预期的 AAS 落地页。
pub const AAS_VERIFY_URL: &str =
    "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp";
const SCHEDULE_REFERER_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.html";
const EXAM_REFERER_URL: &str = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/home/index.html";

#[derive(Debug, Deserialize)]
struct ListResponse<T> {
    code: String,
    #[serde(default)]
    datas: Vec<T>,
}

#[derive(Debug, Deserialize)]
struct WeeklyResponse {
    #[serde(rename = "code")]
    _code: String,
    datas: WeeklySchedule,
}

#[derive(Debug, Deserialize)]
struct ExamResponse {
    code: String,
    #[serde(default)]
    datas: Vec<Exam>,
}

/// 解析已验证的学期包装。
pub fn parse_terms(body: &str) -> Result<Vec<Term>> {
    let response: ListResponse<Term> = parse_json(body)?;
    ensure_ok(&response.code, "schedule term response")?;
    Ok(response.datas)
}

/// 解析已验证的教学周包装。
pub fn parse_weeks(body: &str) -> Result<Vec<Week>> {
    let response: ListResponse<Week> = parse_json(body)?;
    Ok(response.datas)
}

/// 解析周课表包装。
pub fn parse_weekly_schedule(body: &str) -> Result<WeeklySchedule> {
    let response: WeeklyResponse = parse_json(body)?;
    Ok(response.datas)
}

/// 解析今日课表包装。
pub fn parse_today(body: &str) -> Result<Vec<TodayClass>> {
    let response: ListResponse<TodayClass> = parse_json(body)?;
    Ok(response.datas)
}

/// 解析考试安排包装。
pub fn parse_exam(body: &str) -> Result<ExamArrangement> {
    let response: ExamResponse = parse_json(body)?;
    ensure_ok(&response.code, "exam response")?;
    Ok(ExamArrangement {
        arranged: response.datas,
        not_arranged: Vec::new(),
    })
}

/// 通过当前认证路线获取学期。
async fn get_terms_undergraduate(runtime: &mut ClientRuntime) -> Result<Vec<Term>> {
    with_undergraduate_portal(runtime, false, get_terms_after_portal).await
}

async fn get_terms_after_portal(runtime: &mut ClientRuntime) -> Result<Vec<Term>> {
    let url = runtime.url(TERMS_URL)?;
    let referer = runtime.url(SCHEDULE_REFERER_URL)?;
    let response = super::get_with_redirects(
        runtime,
        url,
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
        "schedule",
    )
    .await?;
    super::check_response(&response, "schedule")
        .map_err(UbaaError::with_main_session_invalidated)?;
    parse_terms(&super::body(&response))
}

/// 获取一个学期的教学周。
async fn get_weeks_undergraduate(runtime: &mut ClientRuntime, term: &str) -> Result<Vec<Week>> {
    parse_weeks(&weeks_body_inner(runtime, term, false).await?)
}

async fn get_weeks_for_import_undergraduate(
    runtime: &mut ClientRuntime,
    term: &str,
) -> Result<Vec<Week>> {
    let body = weeks_body_inner(runtime, term, true).await?;
    require_complete_import(&body)?;
    parse_weeks(&body)
}

async fn weeks_body_inner(
    runtime: &mut ClientRuntime,
    term: &str,
    portal_ready: bool,
) -> Result<String> {
    with_undergraduate_portal(runtime, portal_ready, async move |runtime| {
        weeks_body(runtime, term).await
    })
    .await
}

async fn weeks_body(runtime: &mut ClientRuntime, term: &str) -> Result<String> {
    let mut url = url::Url::parse(&runtime.url(WEEKS_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut().append_pair("termCode", term);
    let referer = runtime.url(SCHEDULE_REFERER_URL)?;
    let response = super::get_with_redirects(
        runtime,
        url.to_string(),
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
        "schedule",
    )
    .await?;
    super::check_response(&response, "schedule")
        .map_err(UbaaError::with_main_session_invalidated)?;
    Ok(super::body(&response))
}

/// 获取指定编号的教学周。
async fn get_week_undergraduate(
    runtime: &mut ClientRuntime,
    term: &str,
    week: i32,
) -> Result<WeeklySchedule> {
    parse_weekly_schedule(&week_body_inner(runtime, term, week, false).await?)
}

async fn get_week_for_import_undergraduate(
    runtime: &mut ClientRuntime,
    term: &str,
    week: i32,
) -> Result<WeeklySchedule> {
    let body = week_body_inner(runtime, term, week, true).await?;
    require_complete_import(&body)?;
    parse_weekly_schedule(&body)
}

async fn week_body_inner(
    runtime: &mut ClientRuntime,
    term: &str,
    week: i32,
    portal_ready: bool,
) -> Result<String> {
    with_undergraduate_portal(runtime, portal_ready, async move |runtime| {
        week_body(runtime, term, week).await
    })
    .await
}

async fn week_body(runtime: &mut ClientRuntime, term: &str, week: i32) -> Result<String> {
    let url = runtime.url(WEEK_URL)?;
    let referer = runtime.url(SCHEDULE_REFERER_URL)?;
    let response = super::post_form(
        runtime,
        url,
        &[
            ("termCode", term.into()),
            ("type", "week".into()),
            ("week", week.to_string()),
        ],
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
    )
    .await?;
    super::check_response(&response, "schedule")
        .map_err(UbaaError::with_main_session_invalidated)?;
    Ok(super::body(&response))
}

// 普通读取沿冻结容错；完整导入只能保存已观察到的成功包装。
fn require_complete_import(body: &str) -> Result<()> {
    #[derive(Deserialize)]
    struct Envelope {
        code: String,
    }
    let value: Envelope = parse_json(body)?;
    if value.code == "0" {
        return Ok(());
    }
    Err(UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "返回结果尚不能确认为完整课表",
    ))
}

async fn get_today_for_date_undergraduate(
    runtime: &mut ClientRuntime,
    date: &str,
) -> Result<Vec<TodayClass>> {
    with_undergraduate_portal(runtime, false, async move |runtime| {
        get_today_after_portal(runtime, date).await
    })
    .await
}

async fn get_today_after_portal(
    runtime: &mut ClientRuntime,
    date: &str,
) -> Result<Vec<TodayClass>> {
    let mut url = url::Url::parse(&runtime.url(TODAY_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut()
        .append_pair("rq", date)
        .append_pair("lxdm", "student");
    let referer = runtime.url(SCHEDULE_REFERER_URL)?;
    let response = super::get_with_redirects(
        runtime,
        url.to_string(),
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
        "schedule",
    )
    .await?;
    super::check_response(&response, "schedule")
        .map_err(UbaaError::with_main_session_invalidated)?;
    parse_today(&super::body(&response))
}

/// 获取一个学期的考试安排。
pub(crate) async fn get_exam(runtime: &mut ClientRuntime, term: &str) -> Result<ExamArrangement> {
    if crate::features::academic::identity(runtime).await?
        == crate::features::academic::StudentKind::Graduate
    {
        return crate::features::academic::exams(runtime, term).await;
    }
    with_undergraduate_portal(runtime, false, async move |runtime| {
        get_exam_after_portal(runtime, term).await
    })
    .await
}

async fn get_exam_after_portal(runtime: &mut ClientRuntime, term: &str) -> Result<ExamArrangement> {
    let mut url = url::Url::parse(&runtime.url(EXAM_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut().append_pair("termCode", term);
    let referer = runtime.url(EXAM_REFERER_URL)?;
    let response = super::get_with_redirects(
        runtime,
        url.to_string(),
        &[
            ("Accept", "*/*"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
        "exam",
    )
    .await?;
    super::check_response(&response, "exam").map_err(UbaaError::with_main_session_invalidated)?;
    parse_exam(&super::body(&response))
}

async fn with_undergraduate_portal<T>(
    runtime: &mut ClientRuntime,
    portal_ready: bool,
    read: impl AsyncFnOnce(&mut ClientRuntime) -> Result<T> + Copy,
) -> Result<T> {
    // 导入在同一次扫描中沿用学期查询确认的门户。
    let used_lease = if portal_ready && let Some(token) = byxt_portal_token(runtime) {
        Some(token)
    } else {
        ensure_undergraduate_portal(runtime).await?
    };
    match (used_lease, read(runtime).await) {
        (Some(token), Err(error)) if error.code == ErrorCode::AuthenticationRequired => {
            runtime
                .feature_state()
                .invalidate_byxt_portal_verified(token);
            ensure_undergraduate_portal(runtime).await?;
            read(runtime).await
        }
        (_, result) => result,
    }
}

fn byxt_portal_token(runtime: &ClientRuntime) -> Option<u64> {
    runtime.feature_state().verified_byxt_portal_token(
        runtime.authentication_generation(),
        RealTimestamp::now(),
        BYXT_PORTAL_LEASE,
    )
}

fn verified_byxt_portal_token(runtime: &ClientRuntime) -> Option<u64> {
    byxt_portal_token(runtime).filter(|_| {
        runtime.with_jar_read(|jar| {
            jar.cookies()
                .iter()
                .any(|cookie| BusinessScope::Byxt.owns(runtime.mode(), cookie))
        })
    })
}

/// 仅在未等待门户锁就命中租约时返回编号。
async fn ensure_undergraduate_portal(runtime: &mut ClientRuntime) -> Result<Option<u64>> {
    if let Some(token) = verified_byxt_portal_token(runtime) {
        return Ok(Some(token));
    }
    let owner = runtime.feature_state();
    let _byxt_guard = owner.byxt_gate.lock().await;
    if verified_byxt_portal_token(runtime).is_some() {
        return Ok(None);
    }
    let scope = BusinessScope::Byxt;
    let before = runtime.business_cookies_for_rejection(scope);
    let mut response = probe_undergraduate_portal(runtime).await?;
    if undergraduate_portal_requires_sso(&response) {
        if let Some(rejected) = before {
            runtime.reject_business_session(scope, &rejected);
        }
        activate_undergraduate_portal(runtime).await?;
        response = probe_undergraduate_portal(runtime).await?;
    }
    classify_undergraduate_portal(&response)?;
    owner.mark_byxt_portal_verified(runtime.authentication_generation(), RealTimestamp::now());
    Ok(None)
}

async fn probe_undergraduate_portal(
    runtime: &mut ClientRuntime,
) -> Result<crate::ports::HttpResponse> {
    let referer = runtime.url(SCHEDULE_REFERER_URL)?;
    super::get_with_redirects(
        runtime,
        runtime.url(CURRENT_USER_URL)?,
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
        "schedule",
    )
    .await
}

async fn activate_undergraduate_portal(runtime: &mut ClientRuntime) -> Result<()> {
    let response =
        super::get_with_redirects(runtime, runtime.url(AAS_LOGIN_URL)?, &[], "schedule").await?;
    super::check_response(&response, "schedule")
        .map_err(UbaaError::with_main_session_invalidated)?;
    let final_url = crate::connection::from_webvpn_url(&response.final_url)
        .unwrap_or_else(|_| response.final_url.clone());
    let final_url = url::Url::parse(&final_url).map_err(|_| {
        portal_response_error()
            .with_diagnostic("redirect", "url_invalid")
            .with_http_status(response.status)
    })?;
    let expected_url = url::Url::parse(AAS_VERIFY_URL).map_err(|_| {
        portal_response_error()
            .with_diagnostic("redirect", "url_invalid")
            .with_http_status(response.status)
    })?;
    if final_url.origin() != expected_url.origin() || final_url.path() != expected_url.path() {
        return Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "本科教务门户激活后到达了非预期页面",
        ));
    }
    Ok(())
}

fn undergraduate_portal_requires_sso(response: &crate::ports::HttpResponse) -> bool {
    let text = super::body(response);
    let direct_final = crate::connection::from_webvpn_url(&response.final_url)
        .unwrap_or_else(|_| response.final_url.clone());
    let sso_login = url::Url::parse(&direct_final).is_ok_and(|url| {
        crate::connection::is_valid_auth_target(&url, &["sso.buaa.edu.cn"], false, &[])
            && url.path() == "/login"
    });
    response.status == 401
        || sso_login
        || text.contains("input name=\"execution\"")
        || text.contains("统一身份认证")
}

fn classify_undergraduate_portal(response: &crate::ports::HttpResponse) -> Result<()> {
    if undergraduate_portal_requires_sso(response) {
        return Err(UbaaError::new(
            ErrorCode::AuthenticationRequired,
            ErrorKind::Authentication,
            false,
            "本科教务门户需要认证",
        )
        .with_main_session_invalidated());
    }
    if response.final_url.contains("/jwapp/sys/byrhmhsy/") {
        return Err(UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            false,
            "本科教务门户不支持当前账户",
        ));
    }
    if response.status >= 500 {
        return Err(UbaaError::new(
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            "本科教务门户不可用",
        ));
    }
    if response.status != 200 {
        return Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "本科教务门户探测失败",
        ));
    }
    // 以实际 currentUser 业务响应确认身份，门户 HTML 或任意 JSON 不授予就绪状态。
    let upstream = crate::connection::from_webvpn_url(&response.final_url)?;
    let endpoint = url::Url::parse(&upstream).map_err(|_| {
        portal_response_error()
            .with_diagnostic("redirect", "url_invalid")
            .with_http_status(response.status)
    })?;
    let expected = url::Url::parse(CURRENT_USER_URL).map_err(|_| {
        portal_response_error()
            .with_diagnostic("redirect", "url_invalid")
            .with_http_status(response.status)
    })?;
    if endpoint.origin() != expected.origin() || endpoint.path() != expected.path() {
        return Err(portal_response_error());
    }
    let payload: serde_json::Value = serde_json::from_slice(&response.body).map_err(|cause| {
        portal_response_error()
            .with_json_error(&cause, &response.body)
            .with_http_status(response.status)
    })?;
    if payload.get("code").and_then(serde_json::Value::as_str) != Some("0")
        || payload
            .get("datas")
            .and_then(|data| data.get("userId"))
            .and_then(serde_json::Value::as_str)
            .is_none_or(|id| id.trim().is_empty())
    {
        return Err(portal_response_error());
    }
    Ok(())
}

#[track_caller]
fn portal_response_error() -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        "本科教务门户未返回有效的用户状态",
    )
}

#[track_caller]
fn invalid_url() -> crate::error::UbaaError {
    crate::error::UbaaError::new(
        crate::error::ErrorCode::UpstreamChanged,
        crate::error::ErrorKind::Upstream,
        false,
        "只读地址无效",
    )
}

fn parse_json<T: for<'de> Deserialize<'de>>(body: &str) -> Result<T> {
    serde_json::from_str(body).map_err(|_| {
        UbaaError::new(
            ErrorCode::ParseError,
            ErrorKind::Parse,
            false,
            "只读响应不是有效 JSON",
        )
    })
}

fn ensure_ok(code: &str, context: &str) -> Result<()> {
    if code == "0" {
        Ok(())
    } else {
        Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            format!("{context} returned a nonzero code"),
        ))
    }
}

#[cfg(test)]
mod contract_tests;

#[cfg(test)]
mod portal_tests;

pub(crate) async fn get_exam_terms(runtime: &mut ClientRuntime) -> Result<Vec<Term>> {
    if crate::features::academic::identity(runtime).await?
        == crate::features::academic::StudentKind::Graduate
    {
        crate::features::academic::exam_terms(runtime).await
    } else {
        get_terms_undergraduate(runtime).await
    }
}
