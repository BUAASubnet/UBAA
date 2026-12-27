//! 已验证的成绩学期解析与 `e/m/d` 响应映射。
#![allow(clippy::missing_errors_doc)]

use std::collections::BTreeMap;

use serde::Deserialize;
use serde_json::Value;

use crate::domain::{Grade, GradeData};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};

/// 成绩应用页面和查询地址。
pub const GRADES_URL: &str = "https://app.buaa.edu.cn/buaascore/wap/default/index";

/// 解析后的成绩学期组成部分。
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ScoreTerm {
    /// 学年区间。
    pub year: String,
    /// 学期编号。
    pub semester: u32,
}

/// 解析旧版 `yyyy-yyyy-semester` 学期代码。
pub fn parse_term_code(term_code: &str) -> Result<ScoreTerm> {
    let trimmed = term_code.trim();
    let mut parts = trimmed.split('-');
    let (Some(first), Some(second), Some(semester), None) =
        (parts.next(), parts.next(), parts.next(), parts.next())
    else {
        return Err(invalid_term());
    };
    if first.len() != 4
        || second.len() != 4
        || !first.chars().all(|c| c.is_ascii_digit())
        || !second.chars().all(|c| c.is_ascii_digit())
    {
        return Err(invalid_term());
    }
    let semester = semester.parse().map_err(|_| invalid_term())?;
    Ok(ScoreTerm {
        year: format!("{first}-{second}"),
        semester,
    })
}

#[derive(Debug, Deserialize)]
struct ScoreResponse {
    #[serde(rename = "e")]
    code: i64,
    #[serde(rename = "d")]
    data: Option<BTreeMap<String, ScoreCourse>>,
}

#[derive(Debug, Deserialize)]
struct ScoreCourse {
    #[serde(default)]
    kcmc: Option<String>,
    #[serde(default)]
    kch: Option<String>,
    #[serde(default)]
    xf: Option<Value>,
    #[serde(default)]
    kccj: Option<Value>,
    #[serde(default)]
    fslx: Option<String>,
    #[serde(default)]
    kclx: Option<String>,
}

/// 解析成绩应用已验证的 `e/m/d` 响应。
pub fn parse_scores(term_code: &str, body: &str) -> Result<GradeData> {
    let response: ScoreResponse = serde_json::from_str(body)
        .map_err(|cause| parse_error().with_json_error(&cause, body.as_bytes()))?;
    if response.code != 0 {
        return Err(UbaaError::new(
            ErrorCode::UpstreamChanged,
            ErrorKind::Upstream,
            false,
            "grades response returned a nonzero code",
        )
        .with_diagnostic("response", "business_code_nonzero")
        .with_business_response(body.as_bytes(), None, "e"));
    }
    let scores = response.data.ok_or_else(parse_error)?;
    let grades: Vec<_> = scores
        .into_values()
        .map(|course| Grade {
            course_name: clean(course.kcmc),
            course_code: clean(course.kch),
            credit: value_text(course.xf).and_then(|v| v.parse().ok()),
            score: value_text(course.kccj),
            grade_point: None,
            course_type: clean(course.kclx),
            score_type: clean(course.fslx),
            term_code: Some(term_code.to_string()),
        })
        .collect();
    Ok(GradeData {
        statistics: None,
        undergraduate_statistics: Some(crate::domain::summarize_undergraduate_grades(
            grades
                .iter()
                .map(|grade| (grade.credit, grade.score.as_deref())),
        )),
        term_code: term_code.to_string(),
        grades,
    })
}

/// 使用已验证的激活/查询流程获取并解析一个学期的成绩。
pub(crate) async fn get_grades(
    runtime: &mut crate::runtime::ClientRuntime,
    term_code: &str,
) -> Result<GradeData> {
    if !crate::features::academic::is_term(term_code) && parse_term_code(term_code).is_err() {
        return Err(invalid_term());
    }
    if crate::features::academic::identity(runtime).await?
        == crate::features::academic::StudentKind::Graduate
    {
        crate::features::academic::require_term(term_code)?;
        let overview = crate::features::academic::grades(runtime).await?;
        return Ok(GradeData {
            undergraduate_statistics: None,
            statistics: Some(
                overview
                    .terms
                    .iter()
                    .find(|t| t.term_code == term_code)
                    .map_or_default(|t| t.statistics.clone()),
            ),
            term_code: term_code.into(),
            grades: overview
                .grades
                .into_iter()
                .filter(|g| g.term_code.as_deref() == Some(term_code))
                .collect(),
        });
    }
    let term = parse_term_code(term_code)?;
    let page_url = runtime.url(GRADES_URL)?;
    let page = super::get_with_redirects(
        runtime,
        page_url,
        &[(
            "Accept",
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
        )],
        "grades",
    )
    .await?;
    super::check_response(&page, "grades").map_err(UbaaError::with_main_session_invalidated)?;
    let query_url = runtime.url(GRADES_URL)?;
    let referer = query_url.clone();
    let response = super::post_form(
        runtime,
        query_url,
        &[("xq", term.semester.to_string()), ("year", term.year)],
        &[
            ("Accept", "application/json, text/javascript, */*; q=0.01"),
            ("X-Requested-With", "XMLHttpRequest"),
            ("Referer", &referer),
        ],
    )
    .await?;
    super::check_response(&response, "grades").map_err(UbaaError::with_main_session_invalidated)?;
    parse_scores(term_code, &super::body(&response))
}

fn value_text(value: Option<Value>) -> Option<String> {
    value.and_then(|value| match value {
        Value::Null => None,
        Value::String(value) => clean(Some(value)),
        Value::Number(value) => Some(value.to_string()),
        other => Some(other.to_string()),
    })
}

fn clean(value: Option<String>) -> Option<String> {
    value.and_then(|value| {
        let value = value.trim().to_string();
        (!value.is_empty()).then_some(value)
    })
}

#[track_caller]
fn invalid_term() -> UbaaError {
    UbaaError::invalid_input("term code must use yyyy-yyyy-semester")
}

#[track_caller]
fn parse_error() -> UbaaError {
    UbaaError::parse_error("grades response is not valid JSON")
}

#[cfg(test)]
mod contract_tests;

pub(crate) async fn get_overview(
    runtime: &mut crate::runtime::ClientRuntime,
) -> Result<crate::domain::GradeOverview> {
    if crate::features::academic::identity(runtime).await?
        == crate::features::academic::StudentKind::Graduate
    {
        crate::features::academic::grades(runtime).await
    } else {
        Ok(crate::domain::GradeOverview::default())
    }
}
