//! SPOC 响应包装、分页、详情与提交状态解析。

use serde::Deserialize;
use serde_json::Value;

use super::calendar::normalize_datetime;
use crate::domain::{SpocAssignmentDetail, SpocAssignmentSummary, SpocSubmissionStatus};
use crate::error::{Result, UbaaError};

/// 映射已验证的 SPOC 状态值，不擅自创造新状态。
#[must_use]
pub fn map_submission_status(raw_status: Option<&str>, has_content: bool) -> SpocSubmissionStatus {
    match raw_status.map(str::trim) {
        Some("1" | "已做" | "已提交") => SpocSubmissionStatus::Submitted,
        Some("0" | "未做" | "未提交") => SpocSubmissionStatus::Unsubmitted,
        _ if !has_content => SpocSubmissionStatus::Unsubmitted,
        _ => SpocSubmissionStatus::Unknown,
    }
}

/// 将 HTML 片段转换为安全的纯文本描述。
///
/// 解码全部 HTML 命名与数字实体；块级边界、`<br>` 和原文换行转为换行，
/// 每行折叠空白并去除首尾空白，丢弃空行，不执行脚本或样式内容。
#[must_use]
pub fn to_plain_text(html: &str) -> Option<String> {
    let fragment = scraper::Html::parse_fragment(html);
    let mut raw = String::new();
    collect_plain_text(fragment.root_element(), &mut raw);
    let text = raw
        .lines()
        .map(|line| line.split_whitespace().collect::<Vec<_>>().join(" "))
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join("\n");
    (!text.is_empty()).then_some(text)
}

fn collect_plain_text(element: scraper::ElementRef<'_>, out: &mut String) {
    for child in element.children() {
        if let Some(text) = child.value().as_text() {
            out.push_str(&text.replace('\r', "\n"));
            continue;
        }
        let Some(child) = scraper::ElementRef::wrap(child) else {
            continue;
        };
        match child.value().name() {
            "script" | "style" | "template" | "noscript" | "head" | "title" => {}
            "br" | "hr" => out.push('\n'),
            "td" | "th" => {
                out.push(' ');
                collect_plain_text(child, out);
                out.push(' ');
            }
            name if is_block_element(name) => {
                out.push('\n');
                collect_plain_text(child, out);
                out.push('\n');
            }
            _ => collect_plain_text(child, out),
        }
    }
}

fn is_block_element(name: &str) -> bool {
    matches!(
        name,
        "p" | "div"
            | "li"
            | "ul"
            | "ol"
            | "dl"
            | "dt"
            | "dd"
            | "h1"
            | "h2"
            | "h3"
            | "h4"
            | "h5"
            | "h6"
            | "tr"
            | "table"
            | "thead"
            | "tbody"
            | "tfoot"
            | "caption"
            | "blockquote"
            | "pre"
            | "section"
            | "article"
            | "header"
            | "footer"
            | "aside"
            | "nav"
            | "figure"
            | "figcaption"
            | "address"
    )
}

/// 按冻结解析器规则，将成绩文本规范化为第一个数字值。
#[must_use]
pub fn normalize_score(raw: Option<&str>) -> Option<String> {
    let raw = raw?.trim();
    if raw.is_empty() {
        return None;
    }
    Some(
        regex::Regex::new(r"-?\d+(?:\.\d+)?")
            .expect("static score regex")
            .find(raw)
            .map_or_else(|| raw.to_string(), |value| value.as_str().to_string()),
    )
}

/// 确定性 fixture 使用的响应包装。
#[derive(Debug, Deserialize)]
pub struct Envelope<T> {
    /// 上游状态代码。
    pub code: i64,
    /// 可选消息。
    pub msg: Option<String>,
    /// 可选英文消息。
    #[serde(rename = "msg_en")]
    pub msg_en: Option<String>,
    /// 载荷。
    pub content: Option<T>,
}

/// 解码一个 SPOC 包装，不暴露原始响应体文本。
pub fn parse_envelope<T: for<'de> Deserialize<'de>>(body: &str) -> Result<T> {
    parse_optional_envelope(body)?.ok_or_else(|| {
        UbaaError::upstream_changed("SPOC 响应缺少内容")
            .with_diagnostic("parse", "content_missing")
            .with_business_response(body.as_bytes(), None, "code")
    })
}

/// 根据观察到的原始字段构造稳定摘要。
#[must_use]
pub fn summary(
    assignment_id: String,
    course_id: String,
    course_name: String,
    title: String,
    raw_status: Option<&str>,
    score: Option<&str>,
) -> SpocAssignmentSummary {
    let status = map_submission_status(
        raw_status,
        raw_status.is_some_and(|value| !value.trim().is_empty()),
    );
    SpocAssignmentSummary {
        assignment_id,
        course_id,
        course_name,
        teacher_name: None,
        title,
        start_time: None,
        due_time: None,
        score: normalize_score(score),
        submission_status: status,
        submission_status_text: submission_status_text(status, raw_status),
    }
}

/// 根据摘要和已验证的 HTML 内容构造详情。
#[must_use]
pub fn detail(summary: &SpocAssignmentSummary, html: Option<&str>) -> SpocAssignmentDetail {
    SpocAssignmentDetail {
        assignment_id: summary.assignment_id.clone(),
        course_id: summary.course_id.clone(),
        course_name: summary.course_name.clone(),
        teacher_name: summary.teacher_name.clone(),
        title: summary.title.clone(),
        start_time: summary.start_time.clone(),
        due_time: summary.due_time.clone(),
        score: summary.score.clone(),
        submission_status: summary.submission_status,
        submission_status_text: summary.submission_status_text.clone(),
        content_plain_text: html.and_then(to_plain_text),
        submitted_at: None,
        ..Default::default()
    }
}

pub(super) fn parse_optional_envelope<T: for<'de> Deserialize<'de>>(
    body: &str,
) -> Result<Option<T>> {
    // 失败信封的 content 可为提示文本，不要求符合成功 DTO。
    let envelope: Envelope<Value> = serde_json::from_str(body)
        .map_err(|error| UbaaError::json_error(&error, "SPOC 响应无法解析", body.as_bytes()))?;
    if envelope.code != 200 {
        return Err(classify_envelope_error(&envelope, body));
    }
    envelope
        .content
        .map(|content| {
            serde_json::from_value(content).map_err(|_| {
                UbaaError::upstream_changed("SPOC 响应内容不符合已知结构")
                    .with_diagnostic("parse", "content_shape_invalid")
                    .with_business_response(body.as_bytes(), None, "code")
            })
        })
        .transpose()
}

#[track_caller]
fn classify_envelope_error<T>(envelope: &Envelope<T>, body: &str) -> UbaaError {
    let messages = envelope
        .msg
        .iter()
        .chain(envelope.msg_en.iter())
        .map(String::as_str)
        .collect::<Vec<_>>()
        .join(" ");
    if looks_like_authentication_failure(&messages) || looks_like_authentication_failure(body) {
        spoc_auth_error()
    } else {
        UbaaError::business_rejected("SPOC 拒绝了该请求")
    }
    .with_business_response(body.as_bytes(), None, "code")
}

#[track_caller]
pub(super) fn spoc_auth_error() -> UbaaError {
    UbaaError::authentication_required("SPOC 功能需要认证")
        .with_diagnostic("authentication", "business_session_required")
}

fn looks_like_authentication_failure(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    ["登录", "token", "未认证", "未登录"]
        .into_iter()
        .any(|marker| lower.contains(marker))
}

pub(super) fn merge_detail(
    assignment_id: &str,
    base: &SpocAssignmentSummary,
    raw: &DetailRaw,
    submission: Option<&SubmissionRaw>,
) -> crate::error::Result<SpocAssignmentDetail> {
    if raw.id != assignment_id {
        return Err(detail_id_mismatch());
    }
    let raw_status = submission.and_then(|value| value.tjzt.as_deref());
    let status = map_submission_status(raw_status, submission.is_some());
    let detail_score = normalize_score(raw.zyfs.as_deref());
    let mut merged = summary(
        base.assignment_id.clone(),
        base.course_id.clone(),
        base.course_name.clone(),
        base.title.clone(),
        raw_status,
        detail_score.as_deref().or(base.score.as_deref()),
    );
    merged.teacher_name.clone_from(&base.teacher_name);
    merged.start_time =
        normalize_datetime(raw.zykssj.as_deref()).or_else(|| base.start_time.clone());
    merged.due_time = normalize_datetime(raw.zyjzsj.as_deref()).or_else(|| base.due_time.clone());
    merged.submission_status = status;
    merged.submission_status_text = submission_status_text(status, raw_status);
    let mut detail = detail(&merged, raw.zynr.as_deref());
    detail.submitted_at = submission.and_then(|value| normalize_datetime(value.tjsj.as_deref()));
    detail.attachment =
        raw.zyfjid
            .as_deref()
            .and_then(non_empty)
            .map(|file_id| crate::domain::SpocAttachment {
                file_id,
                file_name: None,
                size_text: None,
                extension: None,
            });
    detail.submitted_file = submission
        .and_then(|value| value.scwjid.as_deref())
        .and_then(non_empty)
        .map(|file_id| crate::domain::SpocSubmittedFile {
            file_id,
            file_name: None,
        });
    detail.submission_count = submission.and_then(SubmissionRaw::submission_count);
    detail.submit_modes = csv(raw.bhtjlx.as_deref()).map(str::to_owned).collect();
    detail.allowed_extensions = csv(raw.xzwjlx.as_deref())
        .map(|ext| ext.trim_start_matches('.'))
        .filter(|ext| !ext.is_empty())
        .map(|ext| format!(".{}", ext.to_ascii_lowercase()))
        .collect();
    detail.max_submissions = raw
        .xztjcs
        .as_deref()
        .and_then(|n| n.parse().ok())
        .filter(|n| *n != 9999);
    detail.is_group_assignment = raw.zylx.as_deref() == Some("2");
    if raw.sfcjzy.as_deref() == Some("1") {
        detail.late_submission_deadline = normalize_datetime(raw.cjzysj.as_deref());
    }
    let reason = if base.course_id.is_empty()
        || raw.sskcid.as_ref().is_some_and(|id| id != &base.course_id)
    {
        Some("作业课程信息不一致")
    } else if detail.is_group_assignment {
        Some("小组作业暂不支持")
    } else if raw.zylx.as_deref() != Some("1") {
        Some("未能核实个人作业类型")
    } else if !detail.submit_modes.iter().any(|mode| mode == "5") {
        Some("不支持文件上传")
    } else if detail
        .submission_count
        .zip(detail.max_submissions)
        .is_some_and(|(count, limit)| count >= limit)
    {
        Some("次数已用完")
    } else {
        None
    };
    detail.submit_unavailable_reason = reason.map(str::to_owned);
    if reason.is_none() {
        detail.submit_action = Some(crate::domain::SpocSubmitAction {
            assignment_id: base.assignment_id.clone(),
            course_id: base.course_id.clone(),
            allowed_extensions: detail.allowed_extensions.clone(),
            max_submissions: detail.max_submissions,
            due_time: detail.due_time.clone(),
            late_submission_deadline: detail.late_submission_deadline.clone(),
        });
    }
    Ok(detail)
}

fn csv(value: Option<&str>) -> impl Iterator<Item = &str> {
    value
        .into_iter()
        .flat_map(|text| text.split(','))
        .map(str::trim)
        .filter(|item| !item.is_empty())
}

#[track_caller]
pub(super) fn detail_id_mismatch() -> crate::error::UbaaError {
    crate::error::UbaaError::new(
        crate::error::ErrorCode::UpstreamChanged,
        crate::error::ErrorKind::Upstream,
        false,
        "SPOC 详情标识与请求的作业不一致",
    )
}

fn submission_status_text(status: SpocSubmissionStatus, raw_status: Option<&str>) -> String {
    match status {
        SpocSubmissionStatus::Submitted => "已提交".into(),
        SpocSubmissionStatus::Unsubmitted => "未提交".into(),
        SpocSubmissionStatus::Unknown => raw_status
            .map(str::trim)
            .filter(|value| !value.is_empty())
            .map_or_else(|| "未知状态".into(), |value| format!("未知状态({value})")),
    }
}

#[derive(Debug, Deserialize)]
pub(super) struct CurrentTerm {
    #[serde(default)]
    pub(super) dqxq: Option<String>,
    #[serde(default)]
    pub(super) mrxq: Option<String>,
}

#[derive(Debug, Deserialize)]
pub(super) struct CourseRaw {
    pub(super) kcid: String,
    pub(super) kcmc: String,
    #[serde(default)]
    pub(super) skjs: Option<String>,
    #[serde(default, deserialize_with = "deserialize_course_code")]
    pub(super) jw_kcdm: Option<String>,
}

fn deserialize_course_code<'de, D: serde::Deserializer<'de>>(
    deserializer: D,
) -> std::result::Result<Option<String>, D::Error> {
    let Some(raw) = Option::<String>::deserialize(deserializer)? else {
        return Ok(None);
    };
    let code = raw.trim();
    if code.is_empty() {
        return Ok(None);
    }
    if raw.chars().any(char::is_control) || code.chars().count() > 64 {
        return Err(serde::de::Error::custom("SPOC 教务课程代码无效"));
    }
    Ok(Some(code.to_owned()))
}

#[derive(Debug, Deserialize)]
pub(super) struct AssignmentPage {
    // 保留此字段，使 serde 校验冻结线协议类型，宿主不对外暴露分页信息。
    #[allow(dead_code)]
    #[serde(default)]
    pub(super) total: u32,
    #[allow(dead_code)]
    #[serde(rename = "pageNum", default = "default_page_num")]
    pub(super) page_num: u32,
    #[allow(dead_code)]
    #[serde(rename = "pageSize", default = "default_page_size")]
    pub(super) page_size: u32,
    #[serde(default = "default_page_num")]
    pub(super) pages: u32,
    #[serde(rename = "hasNextPage", default)]
    pub(super) has_next_page: bool,
    #[serde(default)]
    pub(super) list: Vec<AssignmentRaw>,
}

const fn default_page_num() -> u32 {
    1
}

const fn default_page_size() -> u32 {
    15
}

#[derive(Debug, Deserialize)]
pub(super) struct AssignmentRaw {
    pub(super) zyid: String,
    pub(super) zymc: String,
    #[serde(default)]
    pub(super) sskcid: Option<String>,
    #[serde(default)]
    pub(super) xnxq: Option<String>,
    #[serde(default)]
    pub(super) tjzt: Option<String>,
    #[serde(default)]
    pub(super) mf: Option<String>,
    #[serde(default)]
    pub(super) kcmc: Option<String>,
    #[serde(default)]
    pub(super) zykssj: Option<String>,
    #[serde(default)]
    pub(super) zyjzsj: Option<String>,
}

#[derive(Debug, Deserialize)]
pub(super) struct DetailRaw {
    zyfjid: Option<String>,
    bhtjlx: Option<String>,
    xzwjlx: Option<String>,
    xztjcs: Option<String>,
    zylx: Option<String>,
    sfcjzy: Option<String>,
    cjzysj: Option<String>,
    pub(super) id: String,
    #[allow(dead_code, reason = "详情响应必须携带标题，公开身份信息沿用列表摘要")]
    pub(super) zymc: String,
    #[serde(default)]
    pub(super) zynr: Option<String>,
    #[serde(default)]
    pub(super) zyfs: Option<String>,
    #[serde(default)]
    pub(super) zykssj: Option<String>,
    #[serde(default)]
    pub(super) zyjzsj: Option<String>,
    #[serde(default)]
    pub(super) sskcid: Option<String>,
}

#[derive(Debug, Deserialize)]
pub(super) struct SubmissionRaw {
    pub(super) scwjid: Option<String>,
    ytjcs: Option<String>,
    #[serde(default)]
    pub(super) tjzt: Option<String>,
    #[serde(default)]
    pub(super) tjsj: Option<String>,
}

impl SubmissionRaw {
    pub(super) fn submission_count(&self) -> Option<u32> {
        self.ytjcs.as_deref()?.parse().ok()
    }
}

pub(super) fn resolve_role_code(content: &Value) -> Option<String> {
    ["jsdm", "rolecode", "jsdmList"]
        .into_iter()
        .find_map(|field| first_non_empty_string(content.get(field)))
}

fn first_non_empty_string(value: Option<&Value>) -> Option<String> {
    match value? {
        Value::String(value) => non_empty(value),
        Value::Array(values) => values.iter().find_map(|value| match value {
            Value::String(value) => non_empty(value),
            primitive @ (Value::Number(_) | Value::Bool(_)) => non_empty(&primitive.to_string()),
            Value::Null | Value::Array(_) | Value::Object(_) => None,
        }),
        primitive @ (Value::Number(_) | Value::Bool(_)) => non_empty(&primitive.to_string()),
        Value::Null | Value::Object(_) => None,
    }
}

fn non_empty(value: &str) -> Option<String> {
    (!value.trim().is_empty()).then(|| value.to_string())
}
