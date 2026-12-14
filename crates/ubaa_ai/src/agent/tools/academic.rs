use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, CheckClue, CheckOutcome, DataCategory, ExecutionMode, Invocation, OpaqueLocal,
        PreparedAction, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
pub(super) fn register(registry: &mut ToolRegistry, beijing: bool) {
    registry.register(Read { beijing });
    registry.register(Write);
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AcademicFilter {
    scope: String,
    term: Option<String>,
    all_terms: Option<bool>,
    fit_free: Option<bool>,
    target_ref: Option<RefId>,
    #[serde(rename = "query")]
    _query: Option<String>,
    #[serde(rename = "page")]
    _page: Option<NonZeroU32>,
    #[serde(rename = "limit")]
    _limit: Option<NonZeroU32>,
}
const SCOPES: &[&str] = &[
    "courses",
    "grades",
    "credits",
    "boya_available",
    "boya_enrolled",
    "boya_progress",
    "evaluations",
    "course_materials",
];
struct Read {
    beijing: bool,
}
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_academic_info".try_into().unwrap(),
            "查询教学资料。成绩传 term 或 all_terms；博雅可选课用 fit_free 仅保留空闲时段。课程资料通过 target_ref 进入目录。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"},"all_terms":{"type":"boolean"},"fit_free":{"type":"boolean"},"target_ref":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: AcademicFilter = parse(&args)?;
        let scope = query.scope.as_str();
        if !SCOPES.contains(&scope)
            || query.term.as_ref().is_some_and(|term| {
                term.trim().is_empty() || scope != "grades" || query.all_terms == Some(true)
            })
            || query.all_terms.is_some() && scope != "grades"
            || query.fit_free.is_some() && scope != "boya_available"
            || query.target_ref.is_some() && scope != "course_materials"
        {
            return Err(invalid());
        }
        let mut categories = vec![DataCategory::Daily(scope.into())];
        if query.fit_free == Some(true) {
            categories.extend(super::schedule::categories(&super::schedule::occupied(
                self.beijing,
            )));
        }
        Ok(plan(
            args,
            query.target_ref.into_iter().collect(),
            categories,
        ))
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        projection::refresh(ctx, record)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let parent = call.records.first().map(projection::local).transpose()?;
            if parent.is_some_and(|item| item["scope"] != scope || item["folder"] != true) {
                return Err(invalid());
            }
            let data: Value = facts(
                call.context,
                json!({
                    "domain":"academic", "scope":scope,
                    "term":args["term"], "all_terms":args["all_terms"],
                    "fit_free":args["fit_free"], "query":args["query"],
                    "folder":parent.map(|value| &value["target"])
                }),
            )
            .await?;
            let (key, title, fields) = academic_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let mut result = projection::project(call, &data, entries, fields, title)?;
            if scope == "grades"
                && let Some(statistics) = data.get("statistics").filter(|stats| stats.is_object())
                && let Some(output) = &mut result.model_view.data
            {
                let (_, _, fields) = academic_fields("credits")?;
                let (totals, rows) = projection::fields_for("credits", statistics, fields);
                if !crate::agent::protocol::safe(&totals) {
                    return Err(ToolError::unavailable());
                }
                output["statistics"] = totals;
                result.ui_cards.insert(
                    0,
                    crate::agent::protocol::UiCard::Info {
                        title: "成绩汇总".into(),
                        rows,
                    },
                );
            }
            Ok(result)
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
    "classroom_qr_signin",
];
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "run_academic_action".try_into().unwrap(),
            "按查询引用办理博雅选退课、签到签退或评教。批量评教使用 target_refs。课堂扫码由本人完成。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{"action":{"type":"string","enum":ACTIONS},"target_ref":{"type":"string"},"target_refs":{"type":"array","minItems":1,"items":{"type":"string"}}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: AcademicCommand = parse(&args)?;
        let action = input.action.as_str();
        if !ACTIONS.contains(&action)
            || input
                .target_refs
                .as_ref()
                .is_some_and(|refs| action != "submit_evaluation" || refs.is_empty())
            || usize::from(input.target_ref.is_some()) + usize::from(input.target_refs.is_some())
                != usize::from(action != "classroom_qr_signin")
        {
            return Err(invalid());
        }
        let categories = if action == "classroom_qr_signin" {
            vec![DataCategory::Daily("courses".into())]
        } else {
            vec![]
        };
        let mut result = plan(
            args,
            input
                .target_refs
                .unwrap_or_default()
                .into_iter()
                .chain(input.target_ref)
                .collect(),
            categories,
        );
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        projection::refresh(ctx, record)
    }
    fn check<'call>(
        &'call self,
        ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        projection::check(ctx, clue)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let action = call.arguments["action"].as_str().ok_or_else(invalid)?;
            let mut targets = call
                .records
                .iter()
                .map(projection::local)
                .collect::<Result<Vec<_>, _>>()?;
            if targets.is_empty() {
                targets.push(&Value::Null);
            }
            let mut result = vec![];
            for target in targets {
                let expected = match action {
                    "boya_select" => "boya_available",
                    "submit_evaluation" => "evaluations",
                    "classroom_qr_signin" => "",
                    _ => "boya_enrolled",
                };
                if target["scope"].as_str().unwrap_or_default() != expected {
                    return Err(invalid());
                }
                let warning = match action {
                    "boya_drop" => "退课后可能丧失名额。",
                    "submit_evaluation" => "高风险：评教最终提交后不可撤回。",
                    _ => "",
                };
                let request = json!({"domain":"academic","scope":target["scope"],"action":action,"target":target["target"]});
                result.push(projection::prepare(call, request, warning).await?);
            }
            Ok(result)
        })
    }
}

type AcademicFields = (
    &'static str,
    &'static str,
    &'static [(&'static str, &'static str)],
);
fn academic_fields(scope: &str) -> Result<AcademicFields, ToolError> {
    Ok(match scope {
        "courses" => (
            "courses",
            "课程",
            [
                ("name", "名称"),
                ("term", "学期"),
                ("teacher", "教师"),
                ("credits", "学分"),
            ]
            .as_slice(),
        ),
        "grades" => (
            "grades",
            "成绩",
            [
                ("term", "学期"),
                ("course", "课程"),
                ("credit", "学分"),
                ("score", "成绩"),
                ("gpa", "绩点"),
            ]
            .as_slice(),
        ),
        "credits" => (
            "statistics",
            "学分",
            [
                ("term", "学期"),
                ("course_count", "课程数"),
                ("total_credits", "课程学分合计"),
                ("gpa", "绩点"),
                ("weighted_average", "加权平均"),
                ("gpa_credits", "绩点学分"),
                ("average_credits", "平均分学分"),
            ]
            .as_slice(),
        ),
        "boya_available" | "boya_enrolled" => (
            "boya",
            "博雅课程",
            [
                ("title", "标题"),
                ("category", "分类"),
                ("start", "开始"),
                ("end", "结束"),
                ("campus", "校区"),
                ("location", "地点"),
                ("status", "状态"),
                ("capacity", "容量"),
                ("selected", "已选人数"),
                ("state", "选课状态"),
                ("checkin", "考勤"),
            ]
            .as_slice(),
        ),
        "boya_progress" => (
            "progress",
            "博雅进度",
            [
                ("category", "分类"),
                ("completed", "已完成"),
                ("required", "要求"),
            ]
            .as_slice(),
        ),
        "evaluations" => (
            "evaluations",
            "评教",
            [
                ("course", "课程"),
                ("teacher", "教师"),
                ("evaluated", "已评教"),
            ]
            .as_slice(),
        ),
        "course_materials" => (
            "materials",
            "课程资料",
            [
                ("course", "课程"),
                ("title", "标题"),
                ("kind", "类型"),
                ("size", "大小"),
                ("updated_at", "更新时间"),
                ("folder", "文件夹"),
            ]
            .as_slice(),
        ),
        _ => return Err(invalid()),
    })
}
