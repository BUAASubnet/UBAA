use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{ToolError, ToolProjection},
    runtime::{CallPlan, DataCategory, Invocation, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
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
            "查询院系、校园卡余额、流量、未读邮件数量、运动进度、指南或应用状态。收入和体测需单独授权。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: CampusFilter = parse(&args)?;
        let scope = query.scope.as_str();
        if !SCOPES.contains(&scope)
            || query
                .term
                .as_ref()
                .is_some_and(|term| term.trim().is_empty() || scope != "fitness")
        {
            return Err(invalid());
        }
        let categories = vec![if matches!(scope, "finance" | "fitness") {
            DataCategory::Sensitive(scope.into())
        } else {
            DataCategory::Daily(scope.into())
        }];
        Ok(plan(args, vec![], categories))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let mut data: Value = facts(
                call.context,
                json!({"domain":"campus_info","scope":scope,"query":args["query"],"term":args["term"]}),
            )
            .await?;
            if scope == "campus_card" {
                data["campus_card"] = json!({"balance":data["campus_card"]});
            }
            if scope == "unread_mail_count" {
                data[scope] = json!({"unread_count":data["unread_count"]});
            }
            let (key, title, fields) = match scope {
                "profile" => (
                    "profile",
                    "个人资料",
                    [("department", "院系"), ("campus", "校区")].as_slice(),
                ),
                "campus_card" => ("campus_card", "校园卡", [("balance", "余额")].as_slice()),
                "network" => (
                    "network",
                    "校园网",
                    [
                        ("product", "套餐"),
                        ("used", "已用"),
                        ("remaining", "剩余"),
                        ("billable_remaining", "计费剩余"),
                        ("balance", "余额"),
                    ]
                    .as_slice(),
                ),
                "unread_mail_count" => (
                    "unread_mail_count",
                    "邮件",
                    [("unread_count", "未读数")].as_slice(),
                ),
                "exercise_progress" => (
                    "exercise_progress",
                    "运动进度",
                    [
                        ("period", "周期"),
                        ("completed_count", "完成次数"),
                        ("target_count", "目标次数"),
                    ]
                    .as_slice(),
                ),
                "campus_guide" => (
                    "campus_guide",
                    "校园指南",
                    [("topic", "主题"), ("summary", "说明")].as_slice(),
                ),
                "app_status" => (
                    "app_status",
                    "应用状态",
                    [("route", "路线"), ("online", "在线"), ("campus", "校区")].as_slice(),
                ),
                "finance" => (
                    "finance",
                    "收入",
                    [
                        ("date", "日期"),
                        ("category", "分类"),
                        ("amount", "应发"),
                        ("paid", "实发"),
                    ]
                    .as_slice(),
                ),
                "fitness" => (
                    "fitness",
                    "体测",
                    [
                        ("term", "学期"),
                        ("item", "项目"),
                        ("score", "成绩"),
                        ("level", "等级"),
                        ("result", "结果"),
                    ]
                    .as_slice(),
                ),
                _ => return Err(invalid()),
            };
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let result = projection::project(call, &data, entries, fields, title)?;
            Ok(result)
        })
    }
}
