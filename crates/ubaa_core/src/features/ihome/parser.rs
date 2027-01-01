//! iHome 业务响应解析。
use crate::domain::{
    IhomeAppeal, IhomeCategory, IhomeConfig, IhomeEntry, IhomeEvaluation, IhomeHistory,
    IhomeNotice, IhomePage, IhomePendingEvaluationDepartment, IhomeReply, IhomeScope,
};
use crate::error::{Result, UbaaError};
use serde_json::Value;
#[track_caller]
pub(super) fn invalid() -> UbaaError {
    UbaaError::upstream_changed("iHome 返回的内容不符合已知结构")
        .with_diagnostic("parse", "response_shape_invalid")
}
fn parse_json(body: &str) -> Result<Value> {
    serde_json::from_str(body)
        .map_err(|error| UbaaError::json_error(&error, "iHome 响应无法解析", body.as_bytes()))
}

pub(super) fn wait_evaluation_department(
    body: &str,
) -> Result<Option<IhomePendingEvaluationDepartment>> {
    let value = parse_json(body)?;
    let data = value.get("data");
    let result = match (
        number(&value, "code"),
        value.get("success").and_then(Value::as_bool),
    ) {
        (Some(40001), _)
            if data.is_none_or(|v| v.is_null() || v.as_array().is_some_and(Vec::is_empty)) =>
        {
            Ok(None)
        }
        (Some(20000), Some(true)) => match data {
            Some(Value::Null) => Ok(None),
            Some(Value::Array(items)) if items.is_empty() => Ok(None),
            Some(dept @ Value::Object(_)) => {
                let code = text(dept, "code");
                let name = dept["name"].as_str().unwrap_or_default();
                if dept["code"].is_f64() || code.trim().is_empty() || name.trim().is_empty() {
                    Err(invalid())
                } else {
                    Ok(Some(IhomePendingEvaluationDepartment {
                        code,
                        name: name.to_owned(),
                    }))
                }
            }
            _ => Err(invalid()),
        },
        (_, Some(false)) => Err(UbaaError::business_rejected("iHome 拒绝了该请求")),
        (Some(code), _) if code != 20000 => Err(UbaaError::business_rejected("iHome 拒绝了该请求")),
        _ => Err(invalid()),
    };
    result.map_err(|error| error.with_business_response(body.as_bytes(), None, "code"))
}

pub(crate) fn envelope(body: &str) -> Result<Value> {
    let value = parse_json(body)?;
    let result = match (
        number(&value, "code"),
        value.get("success").and_then(Value::as_bool),
    ) {
        (Some(20000), Some(true)) => value
            .get("data")
            .cloned()
            .ok_or_else(|| invalid().with_diagnostic("parse", "data_missing")),
        (Some(_), Some(_)) => Err(UbaaError::business_rejected("iHome 拒绝了该请求")),
        _ => Err(invalid().with_diagnostic("parse", "envelope_fields_invalid")),
    };
    result.map_err(|error| error.with_business_response(body.as_bytes(), None, "code"))
}
pub(crate) fn expect_success(body: &str) -> Result<()> {
    let value = parse_json(body)?;
    let result = match (
        number(&value, "code"),
        value.get("success").and_then(Value::as_bool),
    ) {
        (None | Some(20000), Some(true)) => Ok(()),
        (Some(40001), _) | (_, Some(false)) | (Some(_), Some(true)) => {
            Err(UbaaError::business_rejected("iHome 拒绝了该请求"))
        }
        _ => Err(invalid().with_diagnostic("parse", "envelope_fields_invalid")),
    };
    result.map_err(|error| error.with_business_response(body.as_bytes(), None, "code"))
}
fn text(v: &Value, k: &str) -> String {
    match v.get(k) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}
fn number(v: &Value, k: &str) -> Option<i64> {
    let n = v.get(k)?;
    n.as_i64().or_else(|| n.as_str()?.parse().ok())
}
fn integer(v: &Value, k: &str) -> Option<i32> {
    number(v, k).and_then(|n| i32::try_from(n).ok())
}
fn objects<'a>(v: &'a Value, k: &'static str) -> Result<Vec<&'a Value>> {
    match v.get(k) {
        None | Some(Value::Null) => Ok(vec![]),
        Some(Value::Array(a)) if a.iter().all(Value::is_object) => Ok(a.iter().collect()),
        _ => Err(invalid().with_json_field(k, "object_array", v.get(k))),
    }
}
fn plain(v: &Value, k: &str) -> String {
    crate::features::spoc::to_plain_text(&text(v, k)).unwrap_or_default()
}
fn id(v: &Value) -> Result<i64> {
    number(v, "id").filter(|n| *n > 0).ok_or_else(|| invalid())
}
fn evaluation(v: &Value) -> Result<IhomeEvaluation> {
    Ok(IhomeEvaluation {
        id: id(v)?,
        department: text(&v["department"], "name"),
        speed: integer(v, "speed").unwrap_or(0),
        satisfaction: integer(v, "satisfaction").unwrap_or(0),
        degree: integer(v, "degree").unwrap_or(0),
        content: plain(v, "content"),
        created_at: text(v, "created_at"),
    })
}
pub(crate) fn appeal(v: &Value) -> Result<IhomeAppeal> {
    let published = text(v, "publish_date");
    let restart = integer(v, "is_restart").unwrap_or(0);
    let departments = objects(v, "departments")?;
    let can_evaluate = integer(v, "reply") == Some(1)
        && !departments.is_empty()
        && integer(v, "appraise_count")
            .is_some_and(|count| usize::try_from(count).is_ok_and(|n| n < departments.len()));
    Ok(IhomeAppeal {
        id: id(v)?,
        content: plain(v, "content"),
        status: text(v, "publish_status_text"),
        category: text(&v["sqlb"], "type_name"),
        published_at: if published.is_empty() {
            text(v, "created_at")
        } else {
            published
        },
        can_evaluate,
        departments: departments.iter().map(|v| text(v, "name")).collect(),
        is_mine: integer(v, "is_user") == Some(1),
        is_followed: integer(v, "is_follow").map(|n| n == 1),
        is_supported: integer(v, "is_praise").map(|n| n == 1),
        follow_count: integer(v, "follow_count"),
        support_count: integer(v, "praise_count"),
        replies: objects(v, "appeal_reply")?
            .iter()
            .map(|v| IhomeReply {
                content: plain(v, "content"),
                department: text(&v["department"], "name"),
                created_at: text(v, "created_at"),
            })
            .collect(),
        evaluations: objects(v, "appraise")?
            .iter()
            .map(|v| evaluation(v))
            .collect::<Result<_>>()?,
        history: objects(v, "change_history")?
            .iter()
            .filter(|v| integer(v, "restart") == Some(restart))
            .map(|v| IhomeHistory {
                content: plain(v, "contents"),
                created_at: text(v, "created_at"),
            })
            .collect(),
    })
}
pub(crate) fn page(v: &Value, scope: IhomeScope) -> Result<IhomePage> {
    let rows = v
        .get("data")
        .and_then(Value::as_array)
        .ok_or_else(|| invalid())?;
    Ok(IhomePage {
        entries: rows
            .iter()
            .map(|v| {
                Ok(if scope == IhomeScope::Appraised {
                    IhomeEntry {
                        appeal: appeal(&v["appeal"])?,
                        evaluation: Some(evaluation(v)?),
                    }
                } else {
                    IhomeEntry {
                        appeal: appeal(v)?,
                        evaluation: None,
                    }
                })
            })
            .collect::<Result<_>>()?,
        page: integer(v, "current_page")
            .filter(|n| *n > 0)
            .ok_or_else(|| invalid())?,
        last_page: integer(v, "last_page")
            .filter(|n| *n >= 0)
            .ok_or_else(|| invalid())?,
        total: integer(v, "total")
            .filter(|n| *n >= 0)
            .ok_or_else(|| invalid())?,
    })
}
pub(super) fn config(settings: &Value, types: &Value) -> Result<IhomeConfig> {
    let values = settings.as_array().ok_or_else(|| invalid())?;
    let setting = |key: &str| values.iter().find(|v| v["key"] == key);
    let find = |key| setting(key).map_or_default(|v| text(v, "value"));
    let label = |key, fallback: &str| {
        let value = find(key);
        if value.trim().is_empty() {
            fallback.to_owned()
        } else {
            value
        }
    };
    let distribution = find("distribution");
    Ok(IhomeConfig {
        support_enabled: find("fabulous") == "1",
        support_label: label("fabulous_show", "支持"),
        appeal_title: label("appeal_title", "我要提诉求"),
        appeal_prompt: label("prompt_content", "请输入内容..."),
        open_to_users_enabled: find("open_to_users") == "1",
        anonymous_enabled: setting("anonymous").is_some_and(|v| text(v, "value") != "1"),
        distribution_department: (!distribution.trim().is_empty())
            .then(|| distribution.trim().to_owned()),
        categories: objects(types, "SQLB")?
            .iter()
            .map(|v| {
                Ok(IhomeCategory {
                    id: id(v)?,
                    name: text(v, "type_name"),
                    desc: text(v, "desc"),
                })
            })
            .collect::<Result<_>>()?,
    })
}
pub(super) fn notice(v: &Value) -> Result<IhomeNotice> {
    Ok(IhomeNotice {
        id: id(v)?,
        title: text(v, "title"),
        content: plain(v, "content"),
        date: text(v, "date"),
    })
}
pub(super) fn notices(v: &Value) -> Result<Vec<IhomeNotice>> {
    v.as_array()
        .ok_or_else(|| invalid())?
        .iter()
        .map(notice)
        .collect()
}
