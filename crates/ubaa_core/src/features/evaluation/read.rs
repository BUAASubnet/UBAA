//! 评教会话激活与 tasks → questionnaires → courses fresh authority 读取。

use serde_json::Value;

use crate::domain::EvaluationCoursesResponse;
use crate::error::Result;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

use super::parser::{
    CourseContext, EvaluationAuthoritySnapshot, canonical_string, parse_course_rows, result_value,
};
use super::{CAS_URL, COURSES_URL, QUESTIONNAIRES_URL, TASKS_URL, upstream_error};

pub(crate) async fn get_all(runtime: &mut ClientRuntime) -> Result<EvaluationCoursesResponse> {
    super::scan::Cursor::read(runtime).await
}

pub(super) async fn read_authority(
    runtime: &mut ClientRuntime,
) -> Result<EvaluationAuthoritySnapshot> {
    super::super::require_session(runtime)?;
    activate(runtime).await?;
    let tasks = fetch_result(runtime, tasks_url(runtime, None)?).await?;
    let task_rows = rows_from_page_or_array(&tasks, "评教任务列表结构无效", true)?;
    let ids = task_rows
        .iter()
        .filter_map(|task| canonical_string(task.as_object()?, "rwid"))
        .collect::<Vec<_>>();
    let mut contexts = Vec::new();
    let forms = fetch_questionnaires(runtime, &ids).await?;
    for (rwid, result) in ids.iter().zip(forms) {
        for form in rows_from_array(&result?, "评教问卷列表结构无效", true)? {
            if let Some(form) = form.as_object()
                && let Some(wjid) = canonical_string(form, "wjid")
            {
                contexts.push(course_context(form, rwid, wjid));
            }
        }
    }
    let courses = fetch_courses(runtime, &contexts).await?;
    let mut entries = Vec::new();
    for (context, result) in contexts.iter().zip(courses) {
        entries.extend(parse_course_rows(&result?, context)?);
    }
    Ok(EvaluationAuthoritySnapshot::finalize(entries))
}

pub(super) fn tasks_url(
    runtime: &ClientRuntime,
    fallback_username: Option<&str>,
) -> Result<url::Url> {
    let mut url = parsed_runtime_url(runtime, TASKS_URL)?;
    let account = runtime.account_name();
    let yhdm = account
        .as_deref()
        .filter(|value| !value.trim().is_empty())
        .or_else(|| fallback_username.filter(|value| !value.trim().is_empty()))
        .unwrap_or_default();
    url.query_pairs_mut()
        .append_pair("yhdm", yhdm)
        .append_pair("pageNum", "1")
        .append_pair("pageSize", "10");
    Ok(url)
}

pub(super) fn questionnaires_url(runtime: &ClientRuntime, rwid: &str) -> Result<url::Url> {
    let mut url = parsed_runtime_url(runtime, QUESTIONNAIRES_URL)?;
    url.query_pairs_mut().append_pair("rwid", rwid);
    Ok(url)
}

pub(super) fn courses_url(runtime: &ClientRuntime, wjid: &str) -> Result<url::Url> {
    let mut url = parsed_runtime_url(runtime, COURSES_URL)?;
    url.query_pairs_mut().append_pair("wjid", wjid);
    Ok(url)
}

pub(super) fn course_context(
    form: &serde_json::Map<String, Value>,
    rwid: &str,
    wjid: String,
) -> CourseContext {
    let msid = canonical_string(form, "msid");
    let has_pattern = msid.is_some() || canonical_string(form, "msmc").is_some();
    CourseContext {
        rwid: rwid.to_owned(),
        wjid,
        msid,
        has_pattern,
    }
}

pub(super) async fn activate(runtime: &mut ClientRuntime) -> Result<()> {
    let response =
        super::super::get_with_redirects(runtime, runtime.url(CAS_URL)?, &[], "评教").await?;
    super::super::check_response(&response, "评教")
        .map_err(crate::error::UbaaError::with_main_session_invalidated)?;
    ensure_activation_terminal(&response)
}

pub(super) fn ensure_activation_terminal(response: &HttpResponse) -> Result<()> {
    let direct = crate::connection::from_webvpn_url(&response.final_url)
        .unwrap_or_else(|_| response.final_url.clone());
    let url = url::Url::parse(&direct).map_err(|_| upstream_error("评教激活终点无效"))?;
    if url.host_str() != Some("spoc.buaa.edu.cn")
        || !(url.path() == "/pjxt" || url.path().starts_with("/pjxt/"))
    {
        return Err(upstream_error("评教激活终点无效"));
    }
    Ok(())
}

pub(super) async fn fetch_result(runtime: &mut ClientRuntime, url: url::Url) -> Result<Value> {
    let expected = url.to_string();
    let response = runtime.request(HttpRequest::get(expected.clone())).await?;
    checked_result(&response, &expected)
}

pub(super) async fn fetch_questionnaires(
    runtime: &mut ClientRuntime,
    ids: &[String],
) -> Result<Vec<Result<Value>>> {
    let urls = ids
        .iter()
        .map(|id| questionnaires_url(runtime, id))
        .collect::<Result<Vec<_>>>()?;
    fetch_batch(runtime, urls).await
}

pub(super) async fn fetch_courses(
    runtime: &mut ClientRuntime,
    contexts: &[CourseContext],
) -> Result<Vec<Result<Value>>> {
    let urls = contexts
        .iter()
        .map(|context| courses_url(runtime, &context.wjid))
        .collect::<Result<Vec<_>>>()?;
    fetch_batch(runtime, urls).await
}

async fn fetch_batch(
    runtime: &mut ClientRuntime,
    urls: Vec<url::Url>,
) -> Result<Vec<Result<Value>>> {
    super::super::require_session(runtime)?;
    let requests = urls
        .iter()
        .map(|url| HttpRequest::get(url.as_str()))
        .collect();
    let responses = runtime.request_readonly_details(requests).await?;
    Ok(responses
        .into_iter()
        .zip(urls)
        .map(|(response, url)| checked_result(&response?, url.as_str()))
        .collect())
}

fn checked_result(response: &HttpResponse, expected: &str) -> Result<Value> {
    super::super::check_response(response, "评教")
        .map_err(crate::error::UbaaError::with_main_session_invalidated)?;
    if response.final_url != expected {
        return Err(upstream_error("评教读取终点无效"));
    }
    result_value(&super::super::body(response))
        .map_err(|error| error.with_http_status(response.status))
}

pub(super) fn parsed_runtime_url(runtime: &ClientRuntime, direct: &str) -> Result<url::Url> {
    url::Url::parse(&runtime.url(direct)?).map_err(|_| upstream_error("评教地址无效"))
}

pub(super) fn rows_from_page_or_array<'a>(
    value: &'a Value,
    message: &'static str,
    strict: bool,
) -> Result<&'a [Value]> {
    if let Some(rows) = value
        .get("list")
        .and_then(Value::as_array)
        .or_else(|| value.as_array())
    {
        return Ok(rows);
    }
    if strict {
        Err(upstream_error(message))
    } else {
        Ok(&[])
    }
}

pub(super) fn rows_from_array<'a>(
    value: &'a Value,
    message: &'static str,
    strict: bool,
) -> Result<&'a [Value]> {
    if let Some(rows) = value.as_array() {
        return Ok(rows);
    }
    if strict {
        Err(upstream_error(message))
    } else {
        Ok(&[])
    }
}

/// 显示完整度只核对可读身份/名称/状态和父上下文，不替代 fresh 写资格。
pub(super) fn course_rows_complete(value: &Value, context: &CourseContext) -> bool {
    value.as_array().is_some_and(|rows| {
        rows.iter().all(|row| {
            row.as_object().is_some_and(|row| {
                ["kcdm", "kcmc", "bpmc"]
                    .iter()
                    .all(|key| canonical_string(row, key).is_some())
                    && row
                        .get("ypjcs")
                        .and_then(Value::as_i64)
                        .is_some_and(|v| v >= 0)
                    && [("rwid", &context.rwid), ("wjid", &context.wjid)]
                        .iter()
                        .all(|(key, expected)| {
                            !row.contains_key(*key)
                                || canonical_string(row, key).as_ref() == Some(*expected)
                        })
                    && context.msid.as_ref().is_none_or(|expected| {
                        !row.contains_key("msid")
                            || canonical_string(row, "msid").as_ref() == Some(expected)
                    })
            })
        })
    })
}
