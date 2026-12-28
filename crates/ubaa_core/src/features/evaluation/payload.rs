//! 冻结本地答案策略与严格 submit JSON 信封构造。

use serde_json::{Map, Value};

use crate::error::Result;

use super::parser::EvaluationCourseAuthority;
use super::upstream_error;

struct SectionQuestion<'a> {
    question: &'a Map<String, Value>,
    counts_toward_score: bool,
}

pub(super) fn build_evaluation_payload(
    course: &EvaluationCourseAuthority,
    topic: &Map<String, Value>,
    question_index: usize,
) -> Result<Vec<Value>> {
    let entity = required_object(topic, "pjxtWjWjbReturnEntity")?;
    let school_sections = required_array(entity, "wjzblist")?;
    let college_sections = optional_array(entity, "yxwjzblist")?;
    let school_questions = collect_questions(school_sections)?;
    let college_questions = collect_questions(college_sections)?;
    if school_questions.is_empty() && college_questions.is_empty() {
        return Err(upstream_error("评教问卷没有题目"));
    }

    let pjmap = topic.get("pjmap").cloned().unwrap_or(Value::Null);
    let payload_rows = required_array(topic, "pjxtPjjgPjjgckb")?;
    if payload_rows.is_empty() {
        return Err(upstream_error("评教题目缺少课程结果模板"));
    }
    let average_by_section = entity
        .get("sfatmsf")
        .and_then(Value::as_str)
        .is_some_and(|value| value == "1");

    let mut result = Vec::new();
    if !school_questions.is_empty() {
        let template = select_template(payload_rows, "1", 0)?;
        let scored_sections = count_scored_sections(school_sections);
        result.push(build_section_group_payload(
            course,
            template,
            &pjmap,
            &school_questions,
            question_index,
            "1",
            average_by_section,
            scored_sections,
        )?);
    }
    if !college_questions.is_empty() {
        let template = select_template(payload_rows, "2", 1)?;
        result.push(build_section_group_payload(
            course,
            template,
            &pjmap,
            &college_questions,
            question_index,
            "2",
            false,
            0,
        )?);
    }
    Ok(result)
}

fn collect_questions(sections: &[Value]) -> Result<Vec<SectionQuestion<'_>>> {
    let mut questions = Vec::new();
    for section in sections {
        let section = section
            .as_object()
            .ok_or_else(|| upstream_error("评教问卷分组结构无效"))?;
        let counts_toward_score = section
            .get("sfcyjs")
            .and_then(Value::as_str)
            .is_none_or(|value| value != "0");
        for question in required_array(section, "tklist")? {
            let question = question
                .as_object()
                .ok_or_else(|| upstream_error("评教题目结构无效"))?;
            questions.push(SectionQuestion {
                question,
                counts_toward_score,
            });
        }
    }
    validate_questions(&questions)?;
    Ok(questions)
}

fn count_scored_sections(sections: &[Value]) -> usize {
    sections
        .iter()
        .filter_map(Value::as_object)
        .filter(|section| {
            section
                .get("sfcyjs")
                .and_then(Value::as_str)
                .is_some_and(|value| value == "1")
        })
        .count()
}

fn select_template<'a>(
    payload_rows: &'a [Value],
    sfxxpj: &str,
    fallback_index: usize,
) -> Result<&'a Map<String, Value>> {
    payload_rows
        .iter()
        .filter_map(Value::as_object)
        .find(|row| row.get("sfxxpj").and_then(Value::as_str) == Some(sfxxpj))
        .or_else(|| payload_rows.get(fallback_index).and_then(Value::as_object))
        .ok_or_else(|| upstream_error("评教课程结果模板结构无效"))
}

#[allow(clippy::too_many_arguments)]
fn build_section_group_payload(
    course: &EvaluationCourseAuthority,
    payload: &Map<String, Value>,
    pjmap: &Value,
    questions: &[SectionQuestion<'_>],
    question_index: usize,
    source_kind: &str,
    average_by_section: bool,
    scored_sections: usize,
) -> Result<Value> {
    validate_payload_identity(course, payload)?;
    let selected_question = pick_downgrade_question(questions, question_index);
    let mut answers = Vec::with_capacity(questions.len());
    let mut total_score = 0.0_f64;
    let mut has_explicit_score = false;

    for (index, item) in questions.iter().enumerate() {
        let (answer, option_score) = build_question_answer(
            course,
            payload,
            item.question,
            source_kind,
            selected_question == Some(index),
        )?;
        if item.counts_toward_score
            && let Some(score) = option_score
        {
            total_score += score;
            has_explicit_score = true;
        }
        answers.push(answer);
    }

    let pjdf = if has_explicit_score {
        let score = if average_by_section {
            let denom = f64::from(u32::try_from(scored_sections.max(1)).unwrap_or(u32::MAX));
            total_score / denom
        } else {
            total_score
        };
        score_value(score)
    } else {
        Value::from(93)
    };

    Ok(serde_json::json!({
        "bprdm": payload.get("bprdm").cloned().unwrap_or(Value::Null),
        "bprmc": required_value(payload, "bprmc")?,
        "kcdm": required_value(payload, "kcdm")?,
        "kcmc": required_value(payload, "kcmc")?,
        "pjdf": pjdf,
        "pjfs": payload.get("pjfs").cloned().unwrap_or_else(|| Value::String("1".into())),
        "pjid": required_value(payload, "pjid")?,
        "pjlx": required_value(payload, "pjlx")?,
        "pjmap": pjmap,
        "pjrdm": required_value(payload, "pjrdm")?,
        "pjrjsdm": required_value(payload, "pjrjsdm")?,
        "pjrxm": required_value(payload, "pjrxm")?,
        "pjsx": 1,
        "pjxxlist": answers,
        "rwh": payload.get("rwh").cloned().unwrap_or(Value::Null),
        "stzjid": payload.get("stzjid").cloned().unwrap_or_else(|| Value::String("xx".into())),
        "wjid": course.target.wjid,
        "wjssrwid": required_value(payload, "wjssrwid")?,
        "wtjjy": "",
        "xhgs": Value::Null,
        "xnxq": required_value(payload, "xnxq")?,
        "sfxxpj": source_kind,
        "sqzt": payload.get("sqzt").cloned().unwrap_or(Value::Null),
        "yxfz": payload.get("yxfz").cloned().unwrap_or(Value::Null),
        "zsxz": required_value(payload, "pjrjsdm")?,
        "sfnm": "1"
    }))
}

/// 仅在多选项单选题中挑选一题降档为第二项；优先选最小正分差题，避免全选相同选项或触发满分/低分理由弹窗。
fn pick_downgrade_question(
    questions: &[SectionQuestion<'_>],
    question_index: usize,
) -> Option<usize> {
    let mut multi_choice = Vec::new();
    let mut min_positive_drop: Option<f64> = None;
    let mut best_drop_indices = Vec::new();

    for (index, item) in questions.iter().enumerate() {
        if item.question.get("tmlx").and_then(Value::as_str) != Some("1") {
            continue;
        }
        let Some(options) = item.question.get("tmxxlist").and_then(Value::as_array) else {
            continue;
        };
        if options.len() <= 1 {
            continue;
        }
        multi_choice.push(index);
        if let (Some(first), Some(second)) = (option_score(&options[0]), option_score(&options[1]))
        {
            let drop = first - second;
            if drop > f64::EPSILON {
                match min_positive_drop {
                    None => {
                        min_positive_drop = Some(drop);
                        best_drop_indices.clear();
                        best_drop_indices.push(index);
                    }
                    Some(best) if drop + 1e-6 < best => {
                        min_positive_drop = Some(drop);
                        best_drop_indices.clear();
                        best_drop_indices.push(index);
                    }
                    Some(best) if (drop - best).abs() <= 1e-6 => {
                        best_drop_indices.push(index);
                    }
                    _ => {}
                }
            }
        }
    }

    let pool = if best_drop_indices.is_empty() {
        &multi_choice
    } else {
        &best_drop_indices
    };
    (!pool.is_empty()).then(|| pool[question_index % pool.len()])
}

fn option_score(option: &Value) -> Option<f64> {
    let value = option.as_object()?.get("xxfz")?;
    value.as_f64().or_else(|| {
        value
            .as_str()
            .and_then(|text| text.trim().parse::<f64>().ok())
    })
}

fn score_value(score: f64) -> Value {
    let rounded = (score * 100.0).round() / 100.0;
    if (rounded - rounded.round()).abs() <= 1e-6 {
        #[allow(clippy::cast_possible_truncation)]
        return Value::from(rounded.round() as i64);
    }
    serde_json::Number::from_f64(rounded).map_or_else(|| Value::from(93), Value::Number)
}

fn validate_questions(questions: &[SectionQuestion<'_>]) -> Result<()> {
    for item in questions {
        let question = item.question;
        required_text(question, "tmid")?;
        let kind = required_text(question, "tmlx")?;
        if kind != "1" && kind != "6" {
            return Err(upstream_error("评教题目类型无效"));
        }
        let options = required_array(question, "tmxxlist")?;
        if options.is_empty() {
            return Err(upstream_error("评教题目缺少选项标识"));
        }
        for option in options {
            required_text(
                option
                    .as_object()
                    .ok_or_else(|| upstream_error("评教题目选项结构无效"))?,
                "tmxxid",
            )?;
        }
    }
    Ok(())
}

fn build_question_answer(
    course: &EvaluationCourseAuthority,
    payload: &Map<String, Value>,
    question: &Map<String, Value>,
    source_kind: &str,
    use_second_option: bool,
) -> Result<(Value, Option<f64>)> {
    let kind = required_text(question, "tmlx")?;
    let choice = kind == "1";
    let options = required_array(question, "tmxxlist")?;
    let first = required_value(
        options[0]
            .as_object()
            .ok_or_else(|| upstream_error("评教题目选项结构无效"))?,
        "tmxxid",
    )?;
    let (selected, selected_score) = if choice && use_second_option && options.len() > 1 {
        let second = required_value(
            options[1]
                .as_object()
                .ok_or_else(|| upstream_error("评教题目选项结构无效"))?,
            "tmxxid",
        )?;
        (Some(second), option_score(&options[1]))
    } else if choice {
        (Some(first.clone()), option_score(&options[0]))
    } else {
        (None, None)
    };
    let mut answer = serde_json::json!({
        "sjly": source_kind,
        "stlx": if choice { "1" } else { "6" },
        "wjid": course.target.wjid,
        "wjssrwid": required_value(payload, "wjssrwid")?,
        "wjstctid": if choice { Value::String(String::new()) } else { first },
        "wjstid": required_value(question, "tmid")?,
        "xxdalist": selected.into_iter().collect::<Vec<_>>(),
    });
    if choice {
        answer["wtjjy"] = Value::String(String::new());
    }
    Ok((answer, selected_score))
}

fn validate_payload_identity(
    course: &EvaluationCourseAuthority,
    payload: &Map<String, Value>,
) -> Result<()> {
    for (key, expected) in [
        ("kcdm", course.target.kcdm.as_str()),
        ("kcmc", course.course_name.as_str()),
        ("bprmc", course.teacher_name.as_str()),
        ("pjrdm", course.pjrdm.as_str()),
        ("xnxq", course.xnxq.as_str()),
    ] {
        if required_text(payload, key)? != expected {
            return Err(upstream_error("评教题目身份与 fresh 课程不一致"));
        }
    }
    if let Some(bpdm) = course.target.bpdm.as_deref()
        && required_text(payload, "bprdm")? != bpdm
    {
        return Err(upstream_error("评教题目教师身份与 fresh 课程不一致"));
    }
    for key in ["pjid", "pjlx", "pjrjsdm", "pjrxm", "wjssrwid"] {
        required_text(payload, key)?;
    }
    Ok(())
}

pub(super) fn build_submit_body(pjjglist: &[Value]) -> Result<Vec<u8>> {
    serde_json::to_vec(&serde_json::json!({
        "pjidlist": [],
        "pjjglist": pjjglist,
        "pjzt": "1"
    }))
    .map_err(|_| upstream_error("评教提交正文无法编码"))
}

fn required_object<'a>(
    map: &'a Map<String, Value>,
    key: &'static str,
) -> Result<&'a Map<String, Value>> {
    map.get(key).and_then(Value::as_object).ok_or_else(|| {
        upstream_error("评教问卷结构无效").with_json_field(key, "object", map.get(key))
    })
}

fn required_array<'a>(map: &'a Map<String, Value>, key: &'static str) -> Result<&'a [Value]> {
    map.get(key)
        .and_then(Value::as_array)
        .map(Vec::as_slice)
        .ok_or_else(|| {
            upstream_error("评教问卷数组结构无效").with_json_field(key, "array", map.get(key))
        })
}

fn optional_array<'a>(map: &'a Map<String, Value>, key: &'static str) -> Result<&'a [Value]> {
    match map.get(key) {
        None | Some(Value::Null) => Ok(&[]),
        Some(Value::Array(items)) => Ok(items.as_slice()),
        Some(other) => {
            Err(upstream_error("评教问卷数组结构无效").with_json_field(key, "array", Some(other)))
        }
    }
}

fn required_text<'a>(map: &'a Map<String, Value>, key: &'static str) -> Result<&'a str> {
    map.get(key)
        .and_then(Value::as_str)
        .filter(|value| !value.is_empty() && *value == value.trim())
        .ok_or_else(|| {
            upstream_error("评教问卷标识无效").with_json_field(key, "text", map.get(key))
        })
}

fn required_value(map: &Map<String, Value>, key: &'static str) -> Result<Value> {
    required_text(map, key)?;
    Ok(map.get(key).expect("required_text 已验证字段").clone())
}
