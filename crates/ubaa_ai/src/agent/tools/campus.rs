use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{ToolError, ToolProjection},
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
    scope: String,
    term: Option<String>,
    #[serde(rename = "query")]
    _query: Option<String>,
    #[serde(rename = "page")]
    _page: Option<NonZeroU32>,
    #[serde(rename = "limit")]
    _limit: Option<NonZeroU32>,
}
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
            "查询院系、校园卡余额、流量、未读邮件数量、运动进度、指南、应用状态、收入或体测。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        if args["scope"]
            .as_str()
            .is_none_or(|scope| !SCOPES.contains(&scope))
        {
            return Err(super::invalid_detail(format!(
                "scope 可选：{}",
                SCOPES.join("、")
            )));
        }
        let query: CampusFilter = parse(&args)?;
        let scope = query.scope.as_str();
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
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let mut data: Value = facts(
                call.context,
                ReadQuery::Info(parse(
                    &json!({"scope":scope,"query":args["query"],"term":args["term"]}),
                )?),
            )
            .await?;
            if scope == "campus_card" {
                data["campus_card"] = json!({"balance":data["campus_card"]});
            }
            if scope == "unread_mail_count" {
                data[scope] = json!({"unread_count":data["unread_count"]});
            }
            let (key, _, fields) = campus_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let result = projection::project(call, &data, entries, fields)?;
            Ok(result)
        })
    }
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
            ["route", "online", "campus"].as_slice(),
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
