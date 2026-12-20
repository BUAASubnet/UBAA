use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{ErrorCode, ToolError, ToolOutput, ToolProjection},
    runtime::{CallPlan, Invocation, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::ReadQuery;
pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Read);
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct CampusFilter {
    scope: Option<String>,
    scopes: Option<Vec<String>>,
    term: Option<String>,
    #[serde(rename = "query")]
    _query: Option<String>,
    #[serde(rename = "page")]
    _page: Option<NonZeroU32>,
    #[serde(rename = "limit")]
    _limit: Option<NonZeroU32>,
}
const SNAPSHOTS: &[&str] = &[
    "profile",
    "campus_card",
    "network",
    "unread_mail_count",
    "exercise_progress",
    "app_status",
];
const SCOPES: &[&str] = &[
    "profile",
    "campus_card",
    "network",
    "unread_mail_count",
    "exercise_progress",
    "campus_guide",
    "app_status",
    "finance",
    "fitness",
];
struct Read;
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_campus_info".try_into().unwrap(),
            "查询院系、校园卡余额、流量、未读邮件数量、运动进度、指南、应用状态、收入或体测。单项用 scope，多项无参数快照用 scopes。体测用 term 指定年份。",
            json!({"type":"object","additionalProperties":false,"properties":{"scopes":{"type":"array","minItems":1,"uniqueItems":true,"items":{"enum":SNAPSHOTS}},"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: CampusFilter = parse(&args)?;
        if let Some(scopes) = query.scopes {
            if args.as_object().is_none_or(|map| map.len() != 1) {
                return Err(super::invalid_arg(
                    "scopes 只能单独传入，不能与 scope 或其他参数同时使用",
                ));
            }
            if scopes.is_empty()
                || scopes.iter().enumerate().any(|(index, scope)| {
                    !SNAPSHOTS.contains(&scope.as_str()) || scopes[..index].contains(scope)
                })
            {
                return Err(super::invalid_detail(format!(
                    "scopes 请选择不重复的快照：{}。体测、指南和收入请分别用单项 scope 查询",
                    SNAPSHOTS.join("、")
                )));
            }
            return Ok(plan(args, vec![], "批量查询校园信息"));
        }
        let scope = query
            .scope
            .as_deref()
            .filter(|scope| SCOPES.contains(scope))
            .ok_or_else(|| {
                super::invalid_detail(format!("请传 scopes 或单项 scope：{}", SCOPES.join("、")))
            })?;
        if query
            .term
            .as_ref()
            .is_some_and(|term| term.trim().is_empty() || scope != "fitness")
        {
            return Err(super::invalid_arg("term 仅用于 fitness，学期不能为空"));
        }
        Ok(plan(args, vec![], campus_fields(scope)?.1))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            if let Some(scopes) = args["scopes"].as_array() {
                return batch(call, scopes).await;
            }
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let data = fetch(call, scope).await?;
            let (key, _, fields) = campus_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let mut result = projection::project(call, &data, entries, fields)?;
            if scope == "fitness"
                && let Some(metrics) = data.get("fitness_metrics")
            {
                result
                    .model_view
                    .data
                    .as_mut()
                    .ok_or_else(ToolError::unavailable)?["fitness_metrics"] = metrics.clone();
                if let Some(info) = &mut result.model_view.coverage
                    && info.state == super::CoverageState::Empty
                {
                    info.state = super::CoverageState::Complete;
                }
            }
            Ok(result)
        })
    }
}
async fn fetch(call: &Invocation<'_>, scope: &str) -> Result<Value, ToolError> {
    let args = &call.arguments;
    let mut data: Value = facts(
        call.context,
        ReadQuery::Info(parse(
            &json!({"scope":scope,"query":args["query"],"term":args["term"]}),
        )?),
    )
    .await?;
    if scope == "campus_card" && data[scope].is_object() {
        data[scope] = json!({"balance":data[scope]});
    }
    if scope == "unread_mail_count" && data["unread_count"].is_number() {
        data[scope] = json!({"unread_count":data["unread_count"]});
    }
    Ok(data)
}
async fn batch(call: &Invocation<'_>, scopes: &[Value]) -> Result<ToolProjection, ToolError> {
    let mut snapshots = json!({});
    let mut missing = vec![];
    let mut stale = false;
    let results = futures_util::future::join_all(
        scopes
            .iter()
            .filter_map(Value::as_str)
            .map(|scope| async move { (scope, fetch(call, scope).await) }),
    )
    .await;
    for (scope, result) in results {
        let data = match result {
            Ok(data) => data,
            Err(error) if matches!(error.code, ErrorCode::AuthRequired | ErrorCode::StaleRef) => {
                return Err(error);
            }
            Err(_) => {
                missing.push(scope.into());
                continue;
            }
        };
        let (key, _, fields) = campus_fields(scope)?;
        let value = match &data[key] {
            Value::Array(items) => Value::Array(
                items
                    .iter()
                    .map(|item| projection::fields_for(item, fields))
                    .collect(),
            ),
            item @ Value::Object(_) => projection::fields_for(item, fields),
            Value::Null | Value::Number(_) | Value::String(_) | Value::Bool(_) => {
                missing.push(scope.into());
                continue;
            }
        };
        if !crate::agent::protocol::safe(&value) {
            missing.push(scope.into());
            continue;
        }
        if data["partial"] == true {
            missing.push(scope.into());
        }
        stale |= data["stale"] == true;
        snapshots[scope] = value;
    }
    let mut output = ToolOutput::ok(snapshots);
    output.coverage = Some(super::coverage(false, missing, stale, false));
    ToolProjection::new(output)
}
fn campus_fields(scope: &str) -> Result<projection::Fields, ToolError> {
    Ok(match scope {
        "profile" => (
            "profile",
            "查询个人资料",
            ["department", "campus"].as_slice(),
        ),
        "campus_card" => ("campus_card", "查询校园卡", ["balance"].as_slice()),
        "network" => (
            "network",
            "查询校园网",
            [
                "product",
                "used",
                "remaining",
                "billable_remaining",
                "balance",
            ]
            .as_slice(),
        ),
        "unread_mail_count" => ("unread_mail_count", "查询邮件", ["unread_count"].as_slice()),
        "exercise_progress" => (
            "exercise_progress",
            "查询运动进度",
            ["period", "completed_count", "target_count"].as_slice(),
        ),
        "campus_guide" => (
            "campus_guide",
            "查询校园指南",
            ["topic", "summary"].as_slice(),
        ),
        "app_status" => (
            "app_status",
            "查询应用状态",
            [
                "route",
                "online",
                "campus",
                "campus_network",
                "local_sessions",
            ]
            .as_slice(),
        ),
        "finance" => (
            "finance",
            "查询收入",
            ["date", "category", "amount", "paid"].as_slice(),
        ),
        "fitness" => (
            "fitness",
            "查询体测",
            ["term", "item", "score", "level", "result"].as_slice(),
        ),
        _ => return Err(invalid()),
    })
}
