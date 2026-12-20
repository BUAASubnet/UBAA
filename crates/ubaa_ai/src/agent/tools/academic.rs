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
struct Read(super::Academic);
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_academic_info".try_into().unwrap(),
            "查询教学资料。成绩传 term 或 all_terms；博雅可选课用 fit_free 仅保留空闲时段。查课程资料先不传 target_ref 列出课程目录，再传课程资料返回的目录 target_ref 进入子目录。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"term":{"type":"string"},"all_terms":{"type":"boolean"},"fit_free":{"type":"boolean"},"target_ref":{"type":"string"}}}),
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
        if query.term.as_ref().is_some_and(|term| {
            term.trim().is_empty() || scope != "grades" || query.all_terms == Some(true)
        }) || query.all_terms.is_some() && scope != "grades"
            || query.fit_free.is_some() && scope != "boya_available"
            || query.target_ref.is_some() && scope != "course_materials"
        {
            return Err(super::invalid_arg(
                "grades 可指定非空 term 或 all_terms=true，不能同时使用；fit_free 仅用于 boya_available，target_ref 仅用于 course_materials",
            ));
        }
        let (_, title, _) = academic_fields(scope)?;
        let mut result = plan(args, query.target_ref.into_iter().collect(), title);
        result.summary = match (query.all_terms, query.fit_free) {
            (Some(true), _) => Some("全部学期".into()),
            (_, Some(true)) => Some("仅空闲时段".into()),
            _ => None,
        };
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let parent = call.records.first().map(projection::local).transpose()?;
            if parent.is_some_and(|item| item["scope"] != scope || item["folder"] != true) {
                return Err(invalid());
            }
            let mut data: Value = facts(
                call.context,
                ReadQuery::Academic(parse(&json!({
                    "scope":scope,
                    "term":args["term"], "all_terms":args["all_terms"],
                    "fit_free":args["fit_free"],
                    "folder":parent.map(|value| &value["target"])
                }))?),
            )
            .await?;
            if matches!(scope, "grades" | "credits") {
                select_grades(&mut data, args["query"].as_str().unwrap_or_default())?;
            }
            let (key, _, fields) = academic_fields(scope)?;
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let mut result = projection::project(call, &data, entries, fields)?;
            if scope == "grades"
                && let Some(statistics) = data.get("statistics").filter(|stats| stats.is_object())
                && let Some(output) = &mut result.model_view.data
            {
                let (_, _, fields) = academic_fields("credits")?;
                let totals = projection::fields_for("credits", statistics, fields);
                if !crate::agent::protocol::safe(&totals) {
                    return Err(ToolError::unavailable());
                }
                output["statistics"] = totals;
                if let Some(terms) = data["term_summaries"].as_array() {
                    let terms = json!(
                        terms
                            .iter()
                            .map(|term| projection::fields_for("credits", term, fields))
                            .collect::<Vec<_>>()
                    );
                    if !crate::agent::protocol::safe(&terms) {
                        return Err(ToolError::unavailable());
                    }
                    output["term_summaries"] = terms;
                }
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
        if input
            .target_refs
            .as_ref()
            .is_some_and(|refs| action != "submit_evaluation" || refs.is_empty())
            || usize::from(input.target_ref.is_some()) + usize::from(input.target_refs.is_some())
                != usize::from(action != "classroom_qr_signin")
        {
            return Err(super::invalid_arg(
                "课堂扫码无需引用，其他操作需要 target_ref，批量评教可改用非空 target_refs",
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
                "classroom_qr_signin" => "课堂扫码签到",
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
                if action == "classroom_qr_signin" {
                    use crate::agent::runtime::{InteractiveInput, InteractiveRequest};
                    result.push(
                        match call.context.interactive(InteractiveRequest::Scan).await? {
                            Some(InteractiveInput::Scan(input)) => {
                                call.context
                                    .prepare_form(ubaa_tools::backend::CampusWrite::Scan(input))
                                    .await?
                            }
                            None => PreparedAction::declined("课堂签到"),
                            _ => return Err(invalid()),
                        },
                    );
                } else {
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
            }
            Ok(result)
        })
    }
}

fn select_grades(data: &mut Value, query: &str) -> Result<(), ToolError> {
    let query = query.trim().to_lowercase();
    let graduate = data["graduate"] == true;
    let rows = data["grades"]
        .as_array_mut()
        .ok_or_else(ToolError::unavailable)?;
    if !query.is_empty() {
        rows.retain(|row| {
            ["course", "course_type"].iter().any(|key| {
                row[key]
                    .as_str()
                    .is_some_and(|value| value.to_lowercase().contains(&query))
            })
        });
    }
    if query.is_empty() && data["statistics"].is_object() {
        return Ok(());
    }
    let selected: Vec<ubaa_tools::backend::GradeFact> =
        serde_json::from_value(data["grades"].clone()).map_err(|_| ToolError::unavailable())?;
    let term = data["statistics"]["term"].as_str().map(str::to_owned);
    let (mut totals, terms) =
        ubaa_tools::backend::GradeTotals::summarize(&selected, term, graduate);
    if selected.iter().any(|row| row.credit.is_none()) {
        totals.total_credits = None;
    }
    data["statistics"] = json!(totals);
    data["term_summaries"] = json!(terms);
    Ok(())
}

fn academic_fields(scope: &str) -> Result<projection::Fields, ToolError> {
    Ok(match scope {
        "courses" => (
            "courses",
            "查询课程",
            ["name", "term", "teacher", "credits"].as_slice(),
        ),
        "grades" => (
            "grades",
            "查询成绩",
            ["term", "course", "credit", "score", "gpa"].as_slice(),
        ),
        "credits" => (
            "statistics",
            "查询学分",
            [
                "term",
                "term_name",
                "arithmetic_average",
                "course_count",
                "total_credits",
                "gpa",
                "weighted_average",
                "gpa_credits",
                "average_credits",
            ]
            .as_slice(),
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
        "course_materials" => (
            "materials",
            "查询课程资料",
            ["course", "title", "kind", "size", "updated_at", "folder"].as_slice(),
        ),
        _ => return Err(invalid()),
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grade_scope_is_filtered_before_aggregation_and_pagination() {
        let mut page = json!({"grades":[{"course":"代数","term":"02","course_type":"Math","credit":1,"score":"100"},{"credit":2,"score":"通过"},{"credit":3,"score":"60"}]});
        select_grades(&mut page, "").unwrap();
        assert_eq!(page["statistics"]["gpa"], 1.75);
        assert_eq!(page["statistics"]["total_credits"], 6.0);
        select_grades(&mut page, " math ").unwrap();
        assert_eq!(page["grades"].as_array().unwrap().len(), 1);
        assert_eq!(page["statistics"]["gpa"], 4.0);
        assert_eq!(page["term_summaries"][0]["gpa"], 4.0);
        assert_eq!(page["statistics"]["arithmetic_average"], 100.0);
        page["graduate"] = json!(true);
        page["statistics"] = json!({"gpa":3.2,"gpa_credits":1.0,"weighted_average":85.0});
        select_grades(&mut page, "").unwrap();
        assert_eq!(page["statistics"]["gpa"], 3.2);
        select_grades(&mut page, "代数").unwrap();
        assert!(page["statistics"]["gpa"].is_null());
        assert!(page["statistics"]["weighted_average"].is_null());
        select_grades(&mut page, "无匹配").unwrap();
        assert_eq!(page["statistics"]["course_count"], 0);
        assert_eq!(page["term_summaries"], json!([]));
    }
}
