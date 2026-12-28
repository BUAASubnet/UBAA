//! 评教 typed preflight、fresh commit 与不可重放最终提交。

use std::collections::HashSet;

use rand::RngExt;
use serde_json::{Map, Value};

use crate::domain::{
    EvaluationBatchResult, EvaluationCourseOutcome, EvaluationCourseResult,
    EvaluationSubmitCoursesRequest, EvaluationSubmitPreflight, EvaluationSubmitTarget,
};
use crate::error::{ErrorCode, Result, UbaaError};
use crate::events::{CoreEvent, CoreEventBus};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;

use super::parser::{EvaluationCourseAuthority, result_value};
use super::payload::{build_evaluation_payload, build_submit_body};
use super::read::read_authority;
use super::{
    CONFIRM_PATTERN_URL, REVISE_URL, SUBMIT_URL, TOPIC_URL, authority_error, invalid_input,
    must_propagate, upstream_error,
};

const UNKNOWN_MESSAGE: &str = "评教提交结果未知，请刷新课程后核对，勿重复提交";

pub(crate) fn validate_submit_courses_request(
    request: &EvaluationSubmitCoursesRequest,
) -> Result<()> {
    if request.targets.is_empty() {
        return Err(invalid_input("评教提交目标不能为空"));
    }
    let mut unique = HashSet::new();
    for target in &request.targets {
        if [
            target.rwid.as_str(),
            target.wjid.as_str(),
            target.kcdm.as_str(),
        ]
        .into_iter()
        .any(|value| value.is_empty() || value != value.trim())
            || target
                .bpdm
                .as_deref()
                .is_some_and(|value| value.is_empty() || value != value.trim())
        {
            return Err(invalid_input("评教提交目标无效"));
        }
        if !unique.insert(target.clone()) {
            return Err(invalid_input("评教提交目标不能重复"));
        }
    }
    Ok(())
}

pub(crate) async fn preflight_submit_courses(
    runtime: &mut ClientRuntime,
    request: &EvaluationSubmitCoursesRequest,
) -> Result<EvaluationSubmitPreflight> {
    validate_submit_courses_request(request)?;
    let snapshot = read_authority(runtime).await?;
    let courses = request
        .targets
        .iter()
        .map(|target| {
            snapshot
                .unique_allowed(target)
                .map(|(course, _)| course.clone())
                .ok_or_else(|| authority_error())
        })
        .collect::<Result<Vec<_>>>()?;
    Ok(EvaluationSubmitPreflight {
        targets: request.targets.clone(),
        courses,
    })
}

fn emit_progress(
    events: Option<&CoreEventBus>,
    completed: usize,
    total: usize,
    current_course: Option<String>,
) {
    if let Some(bus) = events {
        bus.emit(CoreEvent::EvaluationSubmitProgress {
            completed,
            total,
            current_course,
        });
    }
}

fn campus_only_item(
    target: &EvaluationSubmitTarget,
    course_name: String,
    error: UbaaError,
) -> (EvaluationCourseResult, &'static str) {
    let (outcome, stop_message, message) = if error.code == ErrorCode::OutcomeUnknown {
        (
            EvaluationCourseOutcome::OutcomeUnknown,
            "前序课程结果未知且服务仅限校园网访问，本课程未尝试",
            error.message,
        )
    } else {
        (
            EvaluationCourseOutcome::Unattempted,
            "未尝试：该服务当前仅限校园网访问",
            "未尝试：该服务当前仅限校园网访问，请连接校园网或在可用网络环境下重试".into(),
        )
    };
    let mut item = course_result(target, Some(course_name), outcome);
    item.message = message;
    (item, stop_message)
}

pub(crate) async fn submit_courses(
    runtime: &mut ClientRuntime,
    request: EvaluationSubmitCoursesRequest,
    events: Option<&CoreEventBus>,
) -> Result<EvaluationBatchResult> {
    validate_submit_courses_request(&request)?;
    let total = request.targets.len();
    emit_progress(events, 0, total, None);
    let snapshot = read_authority(runtime).await?;
    let mut items = Vec::with_capacity(total);
    let mut confirmed_patterns = HashSet::<(String, String)>::new();
    let mut stop_message = None;
    let mut interruption = None;

    for target in &request.targets {
        if let Some(message) = stop_message {
            items.push(unattempted(
                target,
                snapshot.course_name_for(target),
                message,
            ));
            emit_progress(events, items.len(), total, None);
            continue;
        }
        let Some((course, authority)) = snapshot.unique_allowed(target) else {
            items.push(course_result(
                target,
                snapshot.course_name_for(target),
                EvaluationCourseOutcome::Failure,
            ));
            emit_progress(events, items.len(), total, None);
            continue;
        };
        let course_name = course.kcmc.clone();
        let authority = authority.clone();
        emit_progress(events, items.len(), total, Some(course_name.clone()));
        let mut sent = false;
        let outcome = match submit_one_course(
            runtime,
            &authority,
            &mut confirmed_patterns,
            &mut sent,
        )
        .await
        {
            Err(error) if error.is_campus_network_required() => {
                interruption = Some(error.clone());
                let (item, reason) = campus_only_item(target, course_name, error);
                stop_message = Some(reason);
                items.push(item);
                emit_progress(events, items.len(), total, None);
                continue;
            }
            Err(error) if sent => {
                interruption = Some(unknown_interruption(error));
                EvaluationCourseOutcome::OutcomeUnknown
            }
            Err(error) if error.code == ErrorCode::UpdateRequired && runtime.has_sent_write() => {
                let message = "请先更新客户端，本课程未尝试";
                interruption = Some(error);
                stop_message = Some(message);
                items.push(unattempted(target, Some(course_name), message));
                emit_progress(events, items.len(), total, None);
                continue;
            }
            Err(error)
                if matches!(error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
                    && runtime.has_sent_write() =>
            {
                interruption = Some(error);
                stop_message = Some("前序课程请求网络异常，本课程未尝试");
                EvaluationCourseOutcome::Failure
            }
            outcome => outcome?,
        };
        let mut item = course_result(target, Some(course_name), outcome);
        if outcome == EvaluationCourseOutcome::OutcomeUnknown {
            let error =
                interruption.get_or_insert_with(|| UbaaError::outcome_unknown(UNKNOWN_MESSAGE));
            item.message.clone_from(&error.message);
            stop_message = Some("前序课程结果未知，本课程未尝试");
        }
        items.push(item);
        emit_progress(events, items.len(), total, None);
    }

    let success = items
        .iter()
        .all(|item| item.outcome == EvaluationCourseOutcome::Success);
    let outcome_unknown = items
        .iter()
        .any(|item| item.outcome == EvaluationCourseOutcome::OutcomeUnknown);
    Ok(EvaluationBatchResult {
        items,
        success,
        outcome_unknown,
        interruption,
    })
}

// 批次保留网络错误码和诊断，逐门回执与公开错误只使用固定文案。
fn unknown_interruption(mut error: UbaaError) -> UbaaError {
    let message = if error.code == ErrorCode::Timeout {
        "评教提交超时，结果未知，请刷新课程后核对，勿重复提交"
    } else if error.code == ErrorCode::NetworkError {
        "评教提交时网络中断，结果未知，请刷新课程后核对，勿重复提交"
    } else {
        return error.with_write_outcome_unknown(UNKNOWN_MESSAGE);
    };
    error.retryable = false;
    error.message = message.into();
    error
}

async fn submit_one_course(
    runtime: &mut ClientRuntime,
    course: &EvaluationCourseAuthority,
    confirmed_patterns: &mut HashSet<(String, String)>,
    sent: &mut bool,
) -> Result<EvaluationCourseOutcome> {
    ensure_questionnaire_pattern(runtime, course, confirmed_patterns).await?;
    let topic = match fetch_questionnaire_topic(runtime, course).await {
        Ok(topic) => topic,
        Err(error)
            if must_propagate(&error)
                || matches!(
                    error.code,
                    ErrorCode::NetworkError | ErrorCode::Timeout | ErrorCode::InternalError
                ) =>
        {
            return Err(error);
        }
        Err(_) => return Ok(EvaluationCourseOutcome::Failure),
    };
    let question_index = rand::rng().random_range(0..=usize::MAX);
    let Ok(payload) = build_evaluation_payload(course, &topic, question_index) else {
        return Ok(EvaluationCourseOutcome::Failure);
    };
    submit_final(runtime, &payload, sent).await
}

async fn ensure_questionnaire_pattern(
    runtime: &mut ClientRuntime,
    course: &EvaluationCourseAuthority,
    confirmed_patterns: &mut HashSet<(String, String)>,
) -> Result<()> {
    let key = (course.target.rwid.clone(), course.target.wjid.clone());
    if !course.has_pattern && confirmed_patterns.contains(&key) {
        return Ok(());
    }
    let (direct_url, target_msid) = if course.has_pattern {
        (
            REVISE_URL,
            course
                .msid
                .as_deref()
                .filter(|value| *value != "2")
                .unwrap_or("1"),
        )
    } else {
        (CONFIRM_PATTERN_URL, "1")
    };
    let body = serde_json::to_vec(&serde_json::json!({
        "rwid": course.target.rwid,
        "wjid": course.target.wjid,
        "msid": target_msid,
    }))
    .map_err(|_| upstream_error("评教模式切换正文无法编码"))?;
    let request = HttpRequest::post(runtime.url(direct_url)?, body)
        .with_header("Content-Type", "application/json");
    let expected = request.url.clone();
    let result = async {
        let response = runtime.request(request).await?;
        super::super::check_response(&response, "评教")
            .map_err(crate::error::UbaaError::with_main_session_invalidated)?;
        if response.final_url != expected {
            return Err(upstream_error("评教模式切换终点无效"));
        }
        if !course.has_pattern && (200..300).contains(&response.status) {
            confirmed_patterns.insert(key);
        }
        Ok(())
    }
    .await;
    match result {
        Err(error) if must_propagate(&error) || error.code == ErrorCode::InternalError => {
            Err(error)
        }
        Err(_) | Ok(()) => Ok(()),
    }
}

async fn fetch_questionnaire_topic(
    runtime: &mut ClientRuntime,
    course: &EvaluationCourseAuthority,
) -> Result<Map<String, Value>> {
    let mut url = url::Url::parse(&runtime.url(TOPIC_URL)?)
        .map_err(|_| upstream_error("评教题目地址无效"))?;
    let params = [
        ("id", String::new()),
        ("rwid", course.target.rwid.clone()),
        ("wjid", course.target.wjid.clone()),
        ("zdmc", course.zdmc.clone()),
        ("ypjcs", course.ypjcs.to_string()),
        ("xypjcs", course.xypjcs.to_string()),
        ("sxz", course.sxz.clone()),
        ("pjrdm", course.pjrdm.clone()),
        ("pjrmc", course.pjrmc.clone()),
        ("bpdm", course.target.bpdm.clone().unwrap_or_default()),
        ("bpmc", course.teacher_name.clone()),
        ("kcdm", course.target.kcdm.clone()),
        ("kcmc", course.course_name.clone()),
        ("rwh", course.rwh.clone()),
        ("xn", course.xn.clone()),
        ("xq", course.xq.clone()),
        ("xnxq", course.xnxq.clone()),
        ("pjlxid", course.pjlxid.clone()),
        ("sfksqbpj", course.sfksqbpj.clone()),
        ("yxsfktjst", course.yxsfktjst.clone()),
        ("yxdm", course.ctyxdm.clone()),
    ];
    url.query_pairs_mut()
        .extend_pairs(params.iter().map(|(key, value)| (*key, value.as_str())));
    let expected = url.to_string();
    let response = runtime.request(HttpRequest::get(expected.clone())).await?;
    super::super::check_response(&response, "评教")
        .map_err(crate::error::UbaaError::with_main_session_invalidated)?;
    if response.final_url != expected {
        return Err(upstream_error("评教题目终点无效"));
    }
    let result = result_value(&super::super::body(&response))?;
    let rows = result
        .as_array()
        .ok_or_else(|| upstream_error("评教题目结果结构无效"))?;
    if rows.len() != 1 {
        return Err(upstream_error("评教题目结果不唯一"));
    }
    rows[0]
        .as_object()
        .cloned()
        .ok_or_else(|| upstream_error("评教题目结果结构无效"))
}

async fn submit_final(
    runtime: &mut ClientRuntime,
    pjjglist: &[Value],
    sent: &mut bool,
) -> Result<EvaluationCourseOutcome> {
    let Ok(body) = build_submit_body(pjjglist) else {
        return Ok(EvaluationCourseOutcome::Failure);
    };
    let request = match runtime.url(SUBMIT_URL) {
        Ok(url) => HttpRequest::post(url, body).with_header("Content-Type", "application/json"),
        Err(_) => return Ok(EvaluationCourseOutcome::Failure),
    };
    let expected = request.url.clone();
    let (response, sent_this_course) = runtime
        .request_non_idempotent_with_send_state(request)
        .await;
    *sent = sent_this_course;
    match response {
        Ok(response) => Ok(classify_submit_response(&response, &expected)),
        Err(error) if error.code == ErrorCode::BusinessRejected => {
            Ok(EvaluationCourseOutcome::Failure)
        }
        Err(error) => Err(error),
    }
}

fn classify_submit_response(
    response: &HttpResponse,
    expected_url: &str,
) -> EvaluationCourseOutcome {
    if !(200..300).contains(&response.status) || response.final_url != expected_url {
        return EvaluationCourseOutcome::OutcomeUnknown;
    }
    let Ok(root) = serde_json::from_slice::<Value>(&response.body) else {
        return EvaluationCourseOutcome::OutcomeUnknown;
    };
    let Some(object) = root.as_object() else {
        return EvaluationCourseOutcome::OutcomeUnknown;
    };
    match object.get("code") {
        Some(Value::Number(value)) => match value.as_i64() {
            Some(0 | 200) => EvaluationCourseOutcome::Success,
            Some(_) => EvaluationCourseOutcome::Failure,
            None => EvaluationCourseOutcome::OutcomeUnknown,
        },
        Some(Value::String(value)) => {
            if matches!(value.to_ascii_lowercase().as_str(), "0" | "200" | "success") {
                EvaluationCourseOutcome::Success
            } else {
                EvaluationCourseOutcome::Failure
            }
        }
        _ => EvaluationCourseOutcome::OutcomeUnknown,
    }
}

fn unattempted(
    target: &EvaluationSubmitTarget,
    course_name: Option<String>,
    message: &str,
) -> EvaluationCourseResult {
    EvaluationCourseResult {
        target: target.clone(),
        course_name: course_name.unwrap_or_else(|| "评教课程".into()),
        outcome: EvaluationCourseOutcome::Unattempted,
        message: message.into(),
    }
}

fn course_result(
    target: &EvaluationSubmitTarget,
    course_name: Option<String>,
    outcome: EvaluationCourseOutcome,
) -> EvaluationCourseResult {
    let message = match outcome {
        EvaluationCourseOutcome::Success => "评教已提交",
        EvaluationCourseOutcome::Failure => "评教未提交，请刷新课程后重试",
        EvaluationCourseOutcome::OutcomeUnknown => UNKNOWN_MESSAGE,
        EvaluationCourseOutcome::Unattempted => "前序课程结果未知，本课程未尝试",
    };
    EvaluationCourseResult {
        target: target.clone(),
        course_name: course_name.unwrap_or_else(|| "评教课程".into()),
        outcome,
        message: message.into(),
    }
}

#[cfg(test)]
pub(super) fn classify_submit_response_for_test(
    response: &HttpResponse,
    expected_url: &str,
) -> EvaluationCourseOutcome {
    classify_submit_response(response, expected_url)
}
