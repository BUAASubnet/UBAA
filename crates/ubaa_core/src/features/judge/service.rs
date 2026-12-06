//! Judge 服务激活、请求构造与路线状态缓存。

use std::time::{Duration, Instant};

use crate::domain::{Assignment, Course, JudgeAssignmentDetail};

use super::AssignmentList;
use super::parser::{parse_assignment_page, parse_courses, parse_detail};

/// 官网当前提供的 HTTPS Judge 服务登录地址。
pub const LOGIN_URL: &str =
    "https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fjudge.buaa.edu.cn%2F";
/// Judge 服务主机。
pub const BASE_URL: &str = "https://judge.buaa.edu.cn";

const LIST_TTL: Duration = Duration::from_mins(5);
const DETAIL_TTL: Duration = Duration::from_mins(2);
const BUSINESS_REACTIVATION_LIMIT: usize = 3;

async fn activate(runtime: &mut crate::runtime::ClientRuntime) -> crate::error::Result<()> {
    runtime.set_judge_selected_course(None);
    let response = crate::features::get_with_redirects(
        runtime,
        runtime.url(LOGIN_URL)?,
        judge_headers(),
        "judge",
    )
    .await?;
    check_judge_response(&response)
}

pub(super) async fn get_courses_cached(
    runtime: &mut crate::runtime::ClientRuntime,
    state: &crate::features::state::RouteFeatureState,
    generation: u64,
    activated: &mut bool,
    force_fresh: bool,
) -> crate::error::Result<Vec<Course>> {
    if !force_fresh && let Some(courses) = state.judge.courses(generation, Instant::now(), LIST_TTL)
    {
        return Ok(courses);
    }
    ensure_worker_activated(runtime, activated).await?;
    let mut url =
        url::Url::parse(&format!("{BASE_URL}/courselist.jsp")).map_err(|_| invalid_url())?;
    url.query_pairs_mut().append_pair("courseID", "0");
    runtime.set_judge_selected_course(None);
    let response = get_html(runtime, runtime.url(url.as_str())?, None).await?;
    let html = crate::features::body(&response);
    let courses = tokio::task::spawn_blocking(move || parse_courses(&html))
        .await
        .map_err(|_| crate::error::UbaaError::upstream_changed("希冀课程解析任务未完成"))?;
    state
        .judge
        .store_courses(generation, courses.clone(), Instant::now());
    Ok(courses)
}

pub(super) async fn get_course_assignments_cached(
    runtime: &mut crate::runtime::ClientRuntime,
    state: &crate::features::state::RouteFeatureState,
    generation: u64,
    course: &Course,
    activated: &mut bool,
    force_fresh: bool,
) -> crate::error::Result<AssignmentList> {
    Ok(
        get_assignment_page_cached(runtime, state, generation, course, activated, force_fresh)
            .await?
            .list,
    )
}

pub(crate) struct AssignmentPage {
    pub(crate) list: AssignmentList,
    pub(crate) detail: Option<JudgeAssignmentDetail>,
    pub(crate) source_at: i64,
}

pub(super) async fn get_assignment_page_cached(
    runtime: &mut crate::runtime::ClientRuntime,
    state: &crate::features::state::RouteFeatureState,
    generation: u64,
    course: &Course,
    activated: &mut bool,
    force_fresh: bool,
) -> crate::error::Result<AssignmentPage> {
    if !force_fresh
        && let Some(assignments) =
            state
                .judge
                .assignments(generation, &course.course_id, Instant::now(), LIST_TTL)
    {
        return Ok(AssignmentPage {
            list: assignments,
            detail: None,
            source_at: state
                .judge
                .source_time(Some(&course.course_id), None)
                .unwrap_or_default(),
        });
    }
    ensure_worker_activated(runtime, activated).await?;
    select_course(runtime, &course.course_id).await?;
    let index_url = runtime.url(&format!("{BASE_URL}/assignment/index.jsp"))?;
    let response = get_html(runtime, index_url, Some(&course.course_id)).await?;
    let html = crate::features::body(&response);
    let course_owned = course.clone();
    let page = tokio::task::spawn_blocking(move || parse_assignment_page(&html, &course_owned))
        .await
        .map_err(|_| crate::error::UbaaError::upstream_changed("希冀作业列表解析任务未完成"))?;
    state.judge.store_assignments(
        generation,
        &course.course_id,
        page.list.clone(),
        Instant::now(),
    );
    if let Some(detail) = &page.detail {
        state.judge.store_detail(
            generation,
            &detail.course_id,
            &detail.assignment_id,
            detail.clone(),
            Instant::now(),
        );
    }
    Ok(page)
}

pub(super) async fn get_detail_cached(
    runtime: &mut crate::runtime::ClientRuntime,
    state: &crate::features::state::RouteFeatureState,
    generation: u64,
    assignment: &Assignment,
    activated: &mut bool,
    force_fresh: bool,
) -> crate::error::Result<JudgeAssignmentDetail> {
    if !force_fresh
        && let Some(detail) = state.judge.detail(
            generation,
            &assignment.course_id,
            &assignment.assignment_id,
            Instant::now(),
            DETAIL_TTL,
        )
        && detail.title == assignment.title
        && detail.course_name == assignment.course_name
    {
        return Ok(detail);
    }
    ensure_worker_activated(runtime, activated).await?;
    select_course(runtime, &assignment.course_id).await?;
    let mut detail_url =
        url::Url::parse(&format!("{BASE_URL}/assignment/index.jsp")).map_err(|_| invalid_url())?;
    detail_url
        .query_pairs_mut()
        .append_pair("assignID", &assignment.assignment_id);
    let response = get_html(
        runtime,
        runtime.url(detail_url.as_str())?,
        Some(&assignment.course_id),
    )
    .await?;
    let html = crate::features::body(&response);
    let course_id = assignment.course_id.clone();
    let course_name = assignment.course_name.clone();
    let assignment_id = assignment.assignment_id.clone();
    let title = assignment.title.clone();
    let detail = tokio::task::spawn_blocking(move || {
        parse_detail(&html, &course_id, &course_name, &assignment_id, &title)
    })
    .await
    .map_err(|_| crate::error::UbaaError::upstream_changed("希冀作业详情解析任务未完成"))??;
    state.judge.store_detail(
        generation,
        &assignment.course_id,
        &assignment.assignment_id,
        detail.clone(),
        Instant::now(),
    );
    Ok(detail)
}

pub(crate) async fn select_course(
    runtime: &mut crate::runtime::ClientRuntime,
    course: &str,
) -> crate::error::Result<()> {
    let generation = runtime.feature_state().judge.generation();
    if runtime
        .judge_selected_course()
        .as_ref()
        .is_some_and(|(owner, selected)| *owner == generation && selected == course)
    {
        return Ok(());
    }
    runtime.set_judge_selected_course(None);
    let mut url =
        url::Url::parse(&format!("{BASE_URL}/courselist.jsp")).map_err(|_| invalid_url())?;
    url.query_pairs_mut().append_pair("courseID", course);
    get_html(runtime, runtime.url(url.as_str())?, None).await?;
    runtime.set_judge_selected_course(Some((generation, course.to_owned())));
    Ok(())
}

async fn ensure_worker_activated(
    runtime: &mut crate::runtime::ClientRuntime,
    activated: &mut bool,
) -> crate::error::Result<()> {
    if !*activated {
        activate(runtime).await?;
        *activated = true;
    }
    Ok(())
}

pub(crate) fn judge_headers() -> &'static [(&'static str, &'static str)] {
    &[
        (
            "Accept",
            "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,image/apng,*/*;q=0.8,application/signed-exchange;v=b3;q=0.7",
        ),
        ("Accept-Language", "zh-CN,zh;q=0.9"),
        (
            "User-Agent",
            "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/58.0.3029.110 Safari/537.3",
        ),
    ]
}

async fn request_html(
    runtime: &mut crate::runtime::ClientRuntime,
    url: String,
) -> crate::error::Result<crate::ports::HttpResponse> {
    let result = crate::features::get_with_redirects(runtime, url, judge_headers(), "judge")
        .await
        .and_then(|response| {
            check_judge_response(&response)?;
            Ok(response)
        });
    if result.is_err() {
        runtime.set_judge_selected_course(None);
    }
    result
}

pub(crate) fn check_judge_response(
    response: &crate::ports::HttpResponse,
) -> crate::error::Result<()> {
    let direct_url = crate::connection::from_webvpn_url(&response.final_url)
        .unwrap_or_else(|_| response.final_url.clone());
    let native_login = url::Url::parse(&direct_url).is_ok_and(|url| {
        url.host_str() == Some("judge.buaa.edu.cn") && url.path() == "/indexcs/simple.jsp"
    });
    if native_login || crate::features::body(response).contains("cgstuloginbtn") {
        return Err(crate::error::UbaaError::new(
            crate::error::ErrorCode::AuthenticationRequired,
            crate::error::ErrorKind::Authentication,
            false,
            "希冀业务会话需要重新认证",
        ));
    }
    crate::features::check_response(response, "judge")
}

async fn get_html(
    runtime: &mut crate::runtime::ClientRuntime,
    url: String,
    required_course: Option<&str>,
) -> crate::error::Result<crate::ports::HttpResponse> {
    for reactivations in 0..=BUSINESS_REACTIVATION_LIMIT {
        // 重新激活可能重置服务端当前课程，重试索引/详情前恢复完整选课上下文。
        let selected = if let Some(course) = required_course.filter(|_| reactivations > 0) {
            let mut select_url = url::Url::parse(&format!("{BASE_URL}/courselist.jsp"))
                .map_err(|_| invalid_url())?;
            select_url.query_pairs_mut().append_pair("courseID", course);
            request_html(runtime, runtime.url(select_url.as_str())?)
                .await
                .map(|_| {
                    runtime.set_judge_selected_course(Some((
                        runtime.feature_state().judge.generation(),
                        course.to_owned(),
                    )));
                })
        } else {
            Ok(())
        };
        let checked = match selected {
            Ok(()) => request_html(runtime, url.clone()).await,
            Err(error) => Err(error),
        };
        match checked {
            Ok(response) => return Ok(response),
            Err(error)
                if error.code == crate::error::ErrorCode::AuthenticationRequired
                    && reactivations < BUSINESS_REACTIVATION_LIMIT =>
            {
                activate(runtime).await?;
            }
            Err(error) => return Err(error),
        }
    }
    unreachable!("有界希冀重试循环必定返回")
}

#[track_caller]
fn invalid_url() -> crate::error::UbaaError {
    crate::error::UbaaError::new(
        crate::error::ErrorCode::UpstreamChanged,
        crate::error::ErrorKind::Upstream,
        false,
        "希冀地址无效",
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn 原生登录路径和按钮标记分别拒绝且支持网关地址() {
        for (path, body) in [
            ("/indexcs/simple.jsp", ""),
            ("/courselist.jsp", "<a id=\"cgstuloginbtn\">登录</a>"),
        ] {
            let direct = format!("{BASE_URL}{path}");
            for final_url in [
                direct.clone(),
                crate::connection::to_webvpn_url(&direct).unwrap(),
            ] {
                let response = crate::ports::HttpResponse {
                    status: 200,
                    final_url,
                    headers: std::collections::BTreeMap::new(),
                    body: body.as_bytes().to_vec(),
                };
                assert_eq!(
                    check_judge_response(&response).unwrap_err().code,
                    crate::error::ErrorCode::AuthenticationRequired
                );
            }
        }
    }
}
