use super::{facts, parse, plan, projection};
use crate::agent::{
    protocol::{ToolError, ToolProjection},
    runtime::{CallPlan, Invocation, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::ReadQuery;

pub(super) struct Grades;
#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields, default)]
struct Filter {
    term: Option<String>,
    all_terms: bool,
    summary_only: bool,
    query: String,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
impl ToolHandler for Grades {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_grades".try_into().unwrap(),
            "查询成绩、学分、绩点和分学期统计。term 填学期代码或名称，查全部学期用 all_terms=true。query 按课程关键词过滤，summary_only=true 仅取统计。",
            json!({"type":"object","additionalProperties":false,"properties":{"term":{"type":"string"},"all_terms":{"type":"boolean","default":false},"summary_only":{"type":"boolean","default":false},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1}}}),
        )
    }
    fn plan(&self, mut args: Value) -> Result<CallPlan, ToolError> {
        let filter: Filter = parse(&args)?;
        if filter
            .term
            .as_ref()
            .is_some_and(|term| term.trim().is_empty() || filter.all_terms)
        {
            return Err(super::invalid_arg(
                "term 需填写学期代码或名称，不能与 all_terms=true 同时使用",
            ));
        }
        args["scope"] = json!("grades");
        Ok(plan(args, vec![], "查询成绩与学分"))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let mut data: Value = facts(
                call.context,
                ReadQuery::Academic(parse(
                    &json!({"scope":"grades","term":args["term"],"all_terms":args["all_terms"]}),
                )?),
            )
            .await?;
            select_grades(&mut data, args["query"].as_str().unwrap_or_default())?;
            let grades = data["grades"]
                .as_array()
                .ok_or_else(ToolError::unavailable)?;
            let summary = args["summary_only"] == true;
            let mut result = projection::project(
                call,
                &data,
                if summary { &[] } else { grades },
                &["term", "course", "course_type", "credit", "score", "gpa"],
            )?;
            let output = result
                .model_view
                .data
                .as_mut()
                .ok_or_else(ToolError::unavailable)?;
            output["total_count"] = json!(grades.len());
            output["statistics"] = data["statistics"].take();
            output["term_summaries"] = data["term_summaries"].take();
            if !crate::agent::protocol::safe(output) {
                return Err(ToolError::unavailable());
            }
            if summary
                && let Some(info) = &mut result.model_view.coverage
                && info.state == super::CoverageState::Empty
            {
                info.state = super::CoverageState::Complete;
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
