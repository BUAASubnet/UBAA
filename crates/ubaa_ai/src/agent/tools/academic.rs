use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{RefId, ToolError, ToolProjection},
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::ReadQuery;
pub(super) fn register(registry: &mut ToolRegistry, academic: super::Academic) {
    registry.register(Read(academic));
    registry.register(Write);
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AcademicFilter {
    scope: String,
    fit_free: Option<bool>,
    #[serde(rename = "query")]
    _query: Option<String>,
    #[serde(rename = "page")]
    _page: Option<NonZeroU32>,
    #[serde(rename = "limit")]
    _limit: Option<NonZeroU32>,
}
const SCOPES: &[&str] = &[
    "courses",
    "boya_available",
    "boya_enrolled",
    "boya_progress",
    "evaluations",
];
struct Read(super::Academic);
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_academic_info".try_into().unwrap(),
            "查询课程、博雅可选课、已选课、进度和评教。博雅可选课用 fit_free 仅保留空闲时段，完整详情用 get_item_detail。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"fit_free":{"type":"boolean"}}}),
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
        let query: AcademicFilter = parse(&args)?;
        let scope = query.scope.as_str();
        if self.0 == super::Academic::Graduate && scope.starts_with("boya_") {
            return Err(ToolError::new(
                crate::agent::protocol::ErrorCode::Unsupported,
                "研究生账号没有博雅课程",
            ));
        }
        if query.fit_free.is_some() && scope != "boya_available" {
            return Err(super::invalid_arg("fit_free 仅用于 boya_available"));
        }
        let mut result = plan(args, vec![], academic_fields(scope)?.1);
        result.summary = (query.fit_free == Some(true)).then(|| "仅空闲时段".into());
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let data: Value = facts(
                call.context,
                ReadQuery::Academic(parse(&json!({"scope":scope,"fit_free":args["fit_free"]}))?),
            )
            .await?;
            let (key, _, fields) = academic_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            projection::project(call, &data, entries, fields)
        })
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AcademicCommand {
    action: String,
    target_ref: Option<RefId>,
    target_refs: Option<Vec<RefId>>,
}
const ACTIONS: &[&str] = &[
    "boya_select",
    "boya_drop",
    "boya_signin",
    "boya_signout",
    "submit_evaluation",
];
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "run_academic_action".try_into().unwrap(),
            "按查询引用办理博雅选退课、签到签退或评教。批量评教使用 target_refs。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{"action":{"type":"string","enum":ACTIONS},"target_ref":{"type":"string"},"target_refs":{"type":"array","minItems":1,"items":{"type":"string"}}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: AcademicCommand = parse(&args)?;
        let action = input.action.as_str();
        if input
            .target_refs
            .as_ref()
            .is_some_and(|refs| action != "submit_evaluation" || refs.is_empty())
            || usize::from(input.target_ref.is_some()) + usize::from(input.target_refs.is_some())
                != 1
        {
            return Err(super::invalid_arg(
                "操作需要 target_ref，批量评教可改用非空 target_refs",
            ));
        }
        let mut result = plan(
            args,
            input
                .target_refs
                .unwrap_or_default()
                .into_iter()
                .chain(input.target_ref)
                .collect(),
            match action {
                "boya_select" => "博雅选课",
                "boya_drop" => "博雅退课",
                "boya_signin" => "博雅签到",
                "boya_signout" => "博雅签退",
                "submit_evaluation" => "提交评教",
                _ => {
                    return Err(super::invalid_detail(format!(
                        "action 可选：{}",
                        ACTIONS.join("、")
                    )));
                }
            },
        );
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let action = call.arguments["action"].as_str().ok_or_else(invalid)?;
            let mut result = vec![];
            for record in &call.records {
                let target = projection::local(record)?;
                let expected = match action {
                    "boya_select" => "boya_available",
                    "submit_evaluation" => "evaluations",
                    _ => "boya_enrolled",
                };
                if target["scope"].as_str().unwrap_or_default() != expected {
                    return Err(invalid());
                }
                let target: ubaa_tools::backend::AcademicTarget = parse(&target["target"])?;
                let key = target.key.clone();
                let mut item = call
                    .context
                    .prepare_campus(ubaa_tools::backend::CampusWrite::Academic(
                        parse(&call.arguments["action"])?,
                        target,
                    ))
                    .await?;
                item.canonical_object_key = key;
                item.effect_key = action.into();
                result.push(item);
            }
            Ok(result)
        })
    }
}

fn academic_fields(scope: &str) -> Result<projection::Fields, ToolError> {
    Ok(match scope {
        "courses" => (
            "courses",
            "查询课程",
            ["name", "term", "teacher", "credits"].as_slice(),
        ),
        "boya_available" | "boya_enrolled" => (
            "boya",
            "查询博雅课程",
            [
                "title", "category", "start", "end", "campus", "location", "status", "capacity",
                "selected", "state", "checkin",
            ]
            .as_slice(),
        ),
        "boya_progress" => (
            "progress",
            "查询博雅进度",
            ["category", "completed", "required"].as_slice(),
        ),
        "evaluations" => (
            "evaluations",
            "查询评教",
            ["course", "teacher", "evaluated"].as_slice(),
        ),
        _ => return Err(invalid()),
    })
}
