use super::{ToolRegistry, invalid, parse, plan, projection};
use crate::agent::runtime::{LocalObject, OpaqueLocal, RefKind, RefRecord};
use crate::agent::{
    protocol::{RefId, ToolError, ToolProjection},
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{AcademicRequest, AcademicTarget};
pub(super) fn register(registry: &mut ToolRegistry, academic: super::Academic) {
    registry.register(Read(academic));
    registry.register(Write);
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct AcademicFilter {
    scope: String,
    term: Option<String>,
    fit_free: Option<bool>,
    #[serde(default)]
    all_terms: bool,
    #[serde(rename = "summary_only", default)]
    _summary_only: bool,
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
    "boya_available",
    "boya_enrolled",
    "boya_progress",
    "evaluations",
    "attendance",
];
struct Read(super::Academic);
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "academic_query".try_into().unwrap(),
            "查课程、博雅可选/已选/进度、评教。fit_free仅筛空闲博雅可选课。attendance查iClass考勤，term填学期代码，默认本学期。item_detail查考勤统计明细或博雅详情。grades查成绩、学分、绩点，query筛课程，term填代码或名称。仅grades可传all_terms=true查全部学期（不传term）、summary_only=true只看统计含分学期。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{
                "scope":{"type":"string","enum":SCOPES},"term":{"type":"string"},"query":{"type":"string"},
                "page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},
                "fit_free":{"type":"boolean"},"all_terms":{"type":"boolean"},
                "summary_only":{"type":"boolean"}
            }}),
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
        if query
            .term
            .as_deref()
            .is_some_and(|term| term.trim().is_empty())
        {
            return Err(super::invalid_arg("term 不能为空"));
        }
        if scope == "grades" {
            if query.all_terms && query.term.is_some() {
                return Err(super::invalid_arg("term 不能与 all_terms=true 同时使用"));
            }
            if args.get("fit_free").is_some() || args.get("query").is_some_and(Value::is_null) {
                return Err(super::invalid_arg(
                    "成绩查询不支持 fit_free，query 须为字符串",
                ));
            }
            return Ok(plan(args, vec![], "查询成绩与学分"));
        }
        if args.get("all_terms").is_some() || args.get("summary_only").is_some() {
            return Err(super::invalid_arg(
                "all_terms 和 summary_only 仅用于 grades",
            ));
        }
        if query.fit_free.is_some() && scope != "boya_available" {
            return Err(super::invalid_arg("fit_free 仅用于 boya_available"));
        }
        if query.term.is_some() && scope != "attendance" {
            return Err(super::invalid_arg("term 仅用于 attendance 或 grades"));
        }
        let mut result = plan(args, vec![], academic_fields(scope)?.0);
        result.summary = if query.fit_free == Some(true) {
            Some("仅空闲时段".into())
        } else {
            query
                .term
                .as_deref()
                .map(|term| format!("学期 {}", term.trim()))
        };
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            if scope == "grades" {
                return super::grades::read(call).await;
            }
            let data = call
                .context
                .read_academic(AcademicRequest {
                    scope: parse(&args["scope"])?,
                    fit_free: args["fit_free"].as_bool(),
                    term: args["term"].as_str().map(|value| value.trim().to_owned()),
                    all_terms: None,
                    folder: None,
                })
                .await?;
            let (_, fields) = academic_fields(scope)?;
            let target_record = |target: AcademicTarget| {
                let tag = match scope {
                    "evaluations" | "attendance" => scope,
                    _ => "boya",
                };
                Some(RefRecord::new(
                    RefKind::Object(tag.into()),
                    target.key.clone(),
                    OpaqueLocal::Object(LocalObject::Academic {
                        scope: scope.into(),
                        target,
                    }),
                ))
            };
            let entries: Vec<_> = match scope {
                "courses" => data
                    .courses
                    .ok_or_else(ToolError::unavailable)?
                    .into_iter()
                    .map(|row| {
                        let key = row.key.clone();
                        let name = row.name.clone();
                        let canonical = key.clone().unwrap_or_else(|| format!("course:{name}"));
                        let record = RefRecord::new(
                            RefKind::Object(scope.into()),
                            canonical,
                            OpaqueLocal::Object(LocalObject::Course { key, name }),
                        );
                        (json!(row), Some(record))
                    })
                    .collect(),
                "evaluations" => data
                    .evaluations
                    .ok_or_else(ToolError::unavailable)?
                    .into_iter()
                    .map(|row| (json!(row), target_record(row.target)))
                    .collect(),
                "boya_available" | "boya_enrolled" => data
                    .boya
                    .ok_or_else(ToolError::unavailable)?
                    .into_iter()
                    .map(|row| (json!(row), target_record(row.target)))
                    .collect(),
                "boya_progress" => data
                    .progress
                    .ok_or_else(ToolError::unavailable)?
                    .into_iter()
                    .map(|row| (json!(row), None))
                    .collect(),
                "attendance" => data
                    .attendance
                    .ok_or_else(ToolError::unavailable)?
                    .into_iter()
                    .map(|row| {
                        let record = if row.course_id.trim().is_empty() {
                            None
                        } else {
                            target_record(AcademicTarget {
                                key: format!("attendance:{}", row.course_id),
                                title: row.name.clone(),
                                course_id: row.course_id.clone(),
                                ..Default::default()
                            })
                        };
                        (json!(row), record)
                    })
                    .collect(),
                _ => return Err(invalid()),
            };
            let mut result = projection::project(call, data.partial, data.stale, entries, fields)?;
            if scope == "attendance"
                && let Some(output) = result.model_view.data.as_mut()
            {
                if let Some(term) = data.attendance_term {
                    output["selected_term"] = json!(term);
                }
                if let Some(terms) = data.attendance_terms {
                    output["terms"] = json!(terms);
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
];
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "academic_action".try_into().unwrap(),
            "用academic_query引用。选博雅取boya_available，退课/签到/签退取boya_enrolled。评教取evaluations中eligible=true，批量用target_refs。默认好评，直接提交不可撤回，不能自定分数评语。",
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
                let OpaqueLocal::Object(LocalObject::Academic { scope, target }) =
                    &record.local_payload
                else {
                    return Err(ToolError::stale());
                };
                let expected = match action {
                    "boya_select" => "boya_available",
                    "submit_evaluation" => "evaluations",
                    _ => "boya_enrolled",
                };
                if scope != expected {
                    return Err(super::invalid_detail(format!(
                        "{action} 需要 academic_query(scope={expected}) 返回的引用，当前引用来自 {scope}"
                    )));
                }
                let key = target.key.clone();
                let mut item = call
                    .context
                    .prepare_campus(ubaa_tools::backend::CampusWrite::Academic(
                        parse(&call.arguments["action"])?,
                        target.clone(),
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

fn academic_fields(scope: &str) -> Result<(&'static str, &'static [&'static str]), ToolError> {
    Ok(match scope {
        "courses" => (
            "查询课程",
            ["name", "term", "teacher", "credits"].as_slice(),
        ),
        "boya_available" | "boya_enrolled" => (
            "查询博雅课程",
            [
                "title",
                "category",
                "start",
                "end",
                "campus",
                "location",
                "status",
                "capacity",
                "selected",
                "selectable",
                "already_selected",
                "state",
                "checkin_status",
            ]
            .as_slice(),
        ),
        "boya_progress" => (
            "查询博雅进度",
            ["category", "completed", "required"].as_slice(),
        ),
        "evaluations" => (
            "查询评教",
            ["course", "teacher", "evaluated", "eligible"].as_slice(),
        ),
        "attendance" => (
            "查询课程考勤",
            [
                "name",
                "teacher",
                "term_code",
                "term_name",
                "begin_date",
                "end_date",
            ]
            .as_slice(),
        ),
        _ => return Err(invalid()),
    })
}
