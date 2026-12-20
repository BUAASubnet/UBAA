use super::{draft, invalid, parse, plan};
use crate::agent::{
    protocol::{BeijingDateTime, RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, ExecutionMode, Invocation, OpaqueLocal, PreparedAction, RefRecord, ToolFuture,
        ToolHandler,
    },
};
use chrono::{NaiveDateTime, TimeDelta};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

pub(super) struct Agenda;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Args {
    action: String,
    target_ref: Option<RefId>,
    completed: Option<bool>,
    hidden: Option<bool>,
    note: Option<String>,
    all_day: Option<bool>,
    rrule: Option<String>,
    scope: Option<String>,
    title: Option<String>,
    start: Option<BeijingDateTime>,
    end: Option<BeijingDateTime>,
    anchor_ref: Option<RefId>,
    offset_days: Option<i32>,
    offset_minutes: Option<i32>,
}
pub(super) fn validate_day(
    all_day: bool,
    start: Option<&str>,
    end: Option<&str>,
) -> Result<(), ToolError> {
    if all_day
        && [start, end]
            .iter()
            .any(|time| time.is_none_or(|stamp| !stamp.ends_with("T00:00:00")))
    {
        return Err(ToolError::new(
            crate::agent::protocol::ErrorCode::InvalidArgs,
            "全天日程的 start 和 end 都须为北京时间零点，end 为最后一天的次日零点。",
        ));
    }
    Ok(())
}
fn arguments(value: &Value) -> Result<Args, ToolError> {
    let args: Args = parse(value)?;
    let empty = args.title.is_none()
        && args.all_day.is_none()
        && args.rrule.is_none()
        && args.start.is_none()
        && args.end.is_none()
        && args.anchor_ref.is_none()
        && args.offset_days.is_none()
        && args.offset_minutes.is_none();
    let anchor = args.anchor_ref.is_some();
    let offset = args.offset_days.is_some() || args.offset_minutes.is_some();
    let overlay = args.hidden.is_some() || args.note.is_some();
    if (overlay && args.action != "set_overlay")
        || args
            .rrule
            .as_ref()
            .is_some_and(|rule| rule.trim().is_empty())
        || args.scope.as_deref().is_some_and(|scope| {
            !matches!(scope, "this" | "this_and_future" | "all")
                || !matches!(args.action.as_str(), "update" | "delete")
        })
        || (args.scope.as_deref() == Some("this") && args.rrule.is_some())
    {
        return Err(super::invalid_arg(
            "hidden 和 note 仅用于 set_overlay；scope 仅用于 update 或 delete，可选 this、this_and_future、all，this 不可修改 rrule",
        ));
    }
    let valid = match args.action.as_str() {
        "create" => {
            if !anchor {
                validate_day(
                    args.all_day == Some(true),
                    args.start.as_ref().map(BeijingDateTime::as_str),
                    args.end.as_ref().map(BeijingDateTime::as_str),
                )?;
            }
            args.target_ref.is_none()
                && args.title.is_some()
                && (anchor ^ args.start.is_some())
                && (anchor || !offset)
                && args.completed.is_none()
        }
        "update" => {
            args.target_ref.is_some() && !anchor && !offset && !empty && args.completed.is_none()
        }
        "set_overlay" => {
            args.target_ref.is_some() && empty && (overlay || args.completed.is_some())
        }
        "delete" | "set_completion" | "clear_overlay" => {
            args.target_ref.is_some()
                && empty
                && (args.completed.is_some() == (args.action == "set_completion"))
        }
        _ => false,
    };
    if !valid
        || args
            .title
            .as_ref()
            .is_some_and(|title| title.trim().is_empty())
    {
        return Err(super::invalid_arg(
            "create 需要非空 title 和 start 或 anchor_ref 二选一，修改已有日程需要 target_ref，set_completion 还需 completed",
        ));
    }
    Ok(args)
}

fn anchor_time(record: &RefRecord, args: &Args) -> Result<String, ToolError> {
    let day;
    let base = match &record.local_payload {
        OpaqueLocal::Receipt(receipt) if receipt.start.is_none() && receipt.end.is_none() => {
            day = format!(
                "{}T09:00:00",
                receipt.date.as_ref().ok_or_else(ToolError::stale)?.as_str()
            );
            Some(day.as_str())
        }
        OpaqueLocal::Receipt(receipt) => receipt
            .start
            .as_ref()
            .or(receipt.end.as_ref())
            .map(BeijingDateTime::as_str),
        OpaqueLocal::Object(local) => local["due"].as_str().or(local["start"].as_str()),
        OpaqueLocal::Draft { .. } => None,
    }
    .ok_or_else(ToolError::stale)?;
    let minutes = i64::from(args.offset_days.unwrap_or(0)) * 1440
        + i64::from(args.offset_minutes.unwrap_or(0));
    let date = base
        .parse::<NaiveDateTime>()
        .map_err(|_| invalid())?
        .checked_add_signed(TimeDelta::try_minutes(minutes).ok_or_else(invalid)?)
        .ok_or_else(invalid)?;
    let value = date.format("%Y-%m-%dT%H:%M:%S").to_string();
    BeijingDateTime::try_from(value.clone()).map_err(|_| invalid())?;
    Ok(value)
}

fn request(args: Args, record: Option<&RefRecord>) -> Result<Value, ToolError> {
    let start = if args.anchor_ref.is_some() {
        Some(anchor_time(record.ok_or_else(ToolError::stale)?, &args)?)
    } else {
        args.start.map(|date| date.as_str().to_owned())
    };
    if let (Some(start), Some(end)) = (&start, &args.end)
        && start.as_str() >= end.as_str()
    {
        return Err(invalid());
    }
    if args.action == "create" && args.anchor_ref.is_some() {
        validate_day(
            args.all_day == Some(true),
            start.as_deref(),
            args.end.as_ref().map(BeijingDateTime::as_str),
        )?;
    }
    let mut result = json!({"action":args.action,"title":args.title,"start":start,"end":args.end,"completed":args.completed,"all_day":args.all_day,"rrule":args.rrule,"scope":args.scope});
    if args.target_ref.is_some() {
        let local = match &record.ok_or_else(ToolError::stale)?.local_payload {
            OpaqueLocal::Receipt(receipt) => &receipt.local,
            OpaqueLocal::Object(local) => local,
            OpaqueLocal::Draft { .. } => return Err(ToolError::stale()),
        };
        if matches!(args.action.as_str(), "set_overlay" | "clear_overlay") {
            return Ok(
                json!({"action":args.action,"id":local["school_id"].as_str().ok_or_else(ToolError::stale)?,"school_source":local["school_source"].as_str().ok_or_else(ToolError::stale)?,"title":local["title"],"completed":args.completed,"hidden":args.hidden,"note":args.note}),
            );
        }
        result["id"] = json!(local["agenda_id"].as_str().ok_or_else(ToolError::stale)?);
        if args.action != "set_completion" && local["series_id"].is_string() != args.scope.is_some()
        {
            return Err(invalid());
        }
        result["occurrence_start"] = local["occurrence_start"].clone();
    }
    Ok(result)
}

fn singles(value: &Value) -> Result<Vec<Args>, ToolError> {
    let Some(items) = value.get("items") else {
        return Ok(vec![arguments(value)?]);
    };
    let items = items.as_array().ok_or_else(invalid)?;
    if value["action"] != "create"
        || items.is_empty()
        || value.as_object().is_none_or(|obj| obj.len() != 2)
    {
        return Err(invalid());
    }
    items
        .iter()
        .map(|item| {
            let mut fields = item.as_object().ok_or_else(invalid)?.clone();
            if fields.insert("action".into(), json!("create")).is_some() {
                return Err(invalid());
            }
            arguments(&Value::Object(fields))
        })
        .collect()
}
impl ToolHandler for Agenda {
    fn definition(&self) -> ToolDefinition {
        let mut fields = json!({"title":{"type":"string"},"anchor_ref":{"type":"string"},"offset_days":{"type":"integer"},"offset_minutes":{"type":"integer"},"start":{"type":"string","description":"北京时间 YYYY-MM-DDTHH:MM:SS"},"end":{"type":"string"}});
        fields["all_day"] =
            json!({"type":"boolean","description":"全天日程起止均为北京时间零点，结束日不含在内"});
        fields["rrule"] = json!({"type":"string","description":"创建或更新的 RFC 5545 规则正文，如 FREQ=WEEKLY;COUNT=4。省略保留原规则，draft 不传"});
        let mut props = fields.clone();
        props["scope"] = json!({"enum":["this","this_and_future","all"],"description":"编辑或删除重复日程必填，all 修改系列首项"});
        props["hidden"] = json!({"type":"boolean"});
        props["note"] = json!({"type":"string"});
        props["items"] = json!({"type":"array","minItems":1,"items":{"type":"object","required":["title"],"properties":fields,"additionalProperties":false}});
        props["draft_ref"] = json!({"type":"string"});
        props["items"]["description"] =
            json!("draft 每项须同时传 start 和 end；待办直接用 create，省略 end。");
        props["selected_item_refs"] =
            json!({"type":"array","minItems":1,"items":{"type":"string"}});
        props["action"] = json!({"enum":["draft","create","update","delete","set_completion","set_overlay","clear_overlay"]});
        props["target_ref"] = json!({"type":"string"});
        props["completed"] = json!({"type":"boolean"});
        ToolDefinition::new(
            "manage_agenda".try_into().unwrap(),
            "draft 用 title、start、end、可选 all_day 预览冲突，调整时重新传入全部新版条目。create 可传 draft_ref 和可选的 selected_item_refs，或直接传 items（start 或 anchor_ref 加偏移）。修改删除用 target_ref，修改字段放顶层，完成状态用 completed。学校事项用 set_overlay 设置 completed、hidden 或 note，clear_overlay 清除覆盖，仅更改本机状态，不影响学校系统。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":props}),
        )
    }
    fn plan(&self, value: Value) -> Result<CallPlan, ToolError> {
        let (refs, mode) = if value.get("draft_ref").is_some() || value["action"] == "draft" {
            draft::validate(&value)?
        } else {
            let refs = singles(&value)?
                .into_iter()
                .filter_map(|args| args.target_ref.or(args.anchor_ref))
                .collect();
            (refs, ExecutionMode::Mutating)
        };
        let title = match mode {
            ExecutionMode::ReadOnly => "预览日程冲突",
            ExecutionMode::Mutating => "管理日程",
        };
        let mut result = plan(value, refs, title);
        result.mode = mode;
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(draft::preview(call))
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let requests = if call.arguments.get("draft_ref").is_some() {
                draft::requests(call)?
            } else {
                let mut records = call.records.iter();
                singles(&call.arguments)?
                    .into_iter()
                    .map(|args| {
                        let record = if args.anchor_ref.is_some() || args.target_ref.is_some() {
                            records.next()
                        } else {
                            None
                        };
                        request(args, record)
                    })
                    .collect::<Result<Vec<_>, _>>()?
            };
            let mut batch = Vec::with_capacity(requests.len());
            for request in &requests {
                batch.push(
                    call.context
                        .prepare_campus(ubaa_tools::backend::CampusWrite::Agenda(parse(request)?))
                        .await?,
                );
            }
            let changes = batch
                .iter()
                .map(|item| {
                    let ubaa_tools::backend::CampusWrite::Agenda(change) =
                        &item.campus.as_ref().ok_or_else(invalid)?.command
                    else {
                        return Err(invalid());
                    };
                    Ok(change.clone())
                })
                .collect::<Result<Vec<_>, _>>()?;
            for (index, (request, action)) in requests.iter().zip(&mut batch).enumerate() {
                for (other, peer) in changes.iter().enumerate() {
                    if index != other {
                        action
                            .confirmation
                            .conflicts
                            .extend(changes[index].batch_conflicts(peer));
                    }
                }
                action.canonical_object_key = json!([
                    "agenda",
                    request["school_source"],
                    request["occurrence_start"],
                    request["id"].as_str().map_or_else(
                        || json!([request["title"], request["start"], request["end"]]),
                        |id| json!(id)
                    )
                ])
                .to_string();
                let local = &action.local;
                action.effect_key = json!([
                    local["action"],
                    local["title"],
                    local["start"],
                    local["end"],
                    local["completed"],
                    local["all_day"] == true,
                    local["rrule"],
                    local["scope"],
                    local["hidden"],
                    local["note"]
                ])
                .to_string();
            }
            Ok(batch)
        })
    }
}
