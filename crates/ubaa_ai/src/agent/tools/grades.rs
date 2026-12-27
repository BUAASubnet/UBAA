use super::{parse, plan, projection};
use crate::agent::{
    protocol::{ToolError, ToolProjection},
    runtime::{CallPlan, Invocation, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{AcademicPage, AcademicRequest, AcademicScope, GradeTotals};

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
            "academic_grades".try_into().unwrap(),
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
            let mut data = call
                .context
                .read_academic(AcademicRequest {
                    scope: AcademicScope::Grades,
                    term: args["term"].as_str().map(str::to_owned),
                    all_terms: args["all_terms"].as_bool(),
                    fit_free: None,
                    folder: None,
                })
                .await?;
            select_grades(&mut data, args["query"].as_str().unwrap_or_default())?;
            let grades = data.grades.as_deref().ok_or_else(ToolError::unavailable)?;
            let summary = args["summary_only"] == true;
            let mut result = projection::project(
                call,
                data.partial,
                data.stale,
                (if summary { &[] } else { grades })
                    .iter()
                    .map(|row| projection::info("grades", json!(row))),
                &["term", "course", "course_type", "credit", "score", "gpa"],
            )?;
            let output = result
                .model_view
                .data
                .as_mut()
                .ok_or_else(ToolError::unavailable)?;
            output["total_count"] = json!(grades.len());
            output["statistics"] = json!(data.statistics);
            output["term_summaries"] = json!(data.term_summaries);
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
fn select_grades(data: &mut AcademicPage, query: &str) -> Result<(), ToolError> {
    let query = query.trim().to_lowercase();
    let rows = data.grades.as_mut().ok_or_else(ToolError::unavailable)?;
    if !query.is_empty() {
        rows.retain(|row| {
            [row.course.as_deref(), row.course_type.as_deref()]
                .into_iter()
                .flatten()
                .any(|value| value.to_lowercase().contains(&query))
        });
    } else if data.statistics.is_some() {
        return Ok(());
    }
    let term = data
        .statistics
        .as_ref()
        .and_then(|stats| stats.term.clone());
    let (mut totals, terms) = GradeTotals::summarize(rows, term, data.graduate == Some(true));
    if rows.iter().any(|row| row.credit.is_none()) {
        totals.total_credits = None;
    }
    data.statistics = Some(totals);
    data.term_summaries = Some(terms);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grade_scope_is_filtered_before_aggregation_and_pagination() {
        let mut page = AcademicPage {
            grades: Some(
                serde_json::from_value(json!([
                    {"course":"代数","term":"02","course_type":"Math","credit":1,"score":"100"},
                    {"credit":2,"score":"通过"},
                    {"credit":3,"score":"60"}
                ]))
                .unwrap(),
            ),
            ..Default::default()
        };
        select_grades(&mut page, "").unwrap();
        let totals = page.statistics.as_ref().unwrap();
        assert_eq!(totals.gpa, Some(1.75));
        assert_eq!(totals.total_credits, Some(6.0));
        select_grades(&mut page, " math ").unwrap();
        assert_eq!(page.grades.as_ref().unwrap().len(), 1);
        let totals = page.statistics.as_ref().unwrap();
        assert_eq!(totals.gpa, Some(4.0));
        assert_eq!(page.term_summaries.as_ref().unwrap()[0].gpa, Some(4.0));
        assert_eq!(totals.arithmetic_average, Some(100.0));
        page.graduate = Some(true);
        page.statistics = Some(GradeTotals {
            gpa: Some(3.2),
            gpa_credits: Some(1.0),
            weighted_average: Some(85.0),
            ..Default::default()
        });
        select_grades(&mut page, "").unwrap();
        assert_eq!(page.statistics.as_ref().unwrap().gpa, Some(3.2));
        select_grades(&mut page, "代数").unwrap();
        let totals = page.statistics.as_ref().unwrap();
        assert_eq!((totals.gpa, totals.weighted_average), (None, None));
        select_grades(&mut page, "无匹配").unwrap();
        assert_eq!(page.statistics.unwrap().course_count, 0);
        assert_eq!(page.term_summaries.unwrap().len(), 0);
    }
}
