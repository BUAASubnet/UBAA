use super::{facts, invalid, parse, plan, schedule};
use crate::agent::{
    protocol::{BeijingDateTime, RefId, ToolError},
    runtime::{
        CallPlan, CheckClue, CheckOutcome, ExecutionMode, Invocation, OpaqueLocal, PreparedAction,
        Receipt, RefRecord, ToolFuture, ToolHandler, TurnContext,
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
    items: Option<[Item; 1]>,
    target_ref: Option<RefId>,
    completed: Option<bool>,
    title: Option<String>,
    start: Option<BeijingDateTime>,
    end: Option<BeijingDateTime>,
    anchor_ref: Option<RefId>,
    offset_days: Option<i32>,
    offset_minutes: Option<i32>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    title: String,
    start: Option<BeijingDateTime>,
    end: Option<BeijingDateTime>,
    anchor_ref: Option<RefId>,
    offset_days: Option<i32>,
    offset_minutes: Option<i32>,
}

fn arguments(value: &Value) -> Result<Args, ToolError> {
    let mut args: Args = parse(value)?;
    let empty = args.title.is_none()
        && args.start.is_none()
        && args.end.is_none()
        && args.anchor_ref.is_none()
        && args.offset_days.is_none()
        && args.offset_minutes.is_none();
    if let Some([item]) = args.items.take() {
        if args.action != "create" || !empty {
            return Err(invalid());
        }
        args.title = Some(item.title);
        args.start = item.start;
        args.end = item.end;
        args.anchor_ref = item.anchor_ref;
        args.offset_days = item.offset_days;
        args.offset_minutes = item.offset_minutes;
    }
    let anchor = args.anchor_ref.is_some();
    let offset = args.offset_days.is_some() || args.offset_minutes.is_some();
    let valid = match args.action.as_str() {
        "create" => {
            args.target_ref.is_none()
                && args.title.is_some()
                && (anchor ^ args.start.is_some())
                && (anchor || !offset)
                && args.completed.is_none()
        }
        "update" => {
            args.target_ref.is_some() && !anchor && !offset && !empty && args.completed.is_none()
        }
        "delete" | "set_completion" => {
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
        return Err(invalid());
    }
    Ok(args)
}

fn anchor_time(record: &RefRecord, args: &Args) -> Result<String, ToolError> {
    let base = match &record.local_payload {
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

fn request(call: &Invocation<'_>) -> Result<Value, ToolError> {
    let args = arguments(&call.arguments)?;
    let start = if args.anchor_ref.is_some() {
        Some(anchor_time(&call.records[0], &args)?)
    } else {
        args.start.map(|date| date.as_str().to_owned())
    };
    if let (Some(start), Some(end)) = (&start, &args.end)
        && start.as_str() >= end.as_str()
    {
        return Err(invalid());
    }
    let id = if args.target_ref.is_some() {
        let local = match &call.records[0].local_payload {
            OpaqueLocal::Receipt(receipt) => &receipt.local,
            OpaqueLocal::Object(local) => local,
            OpaqueLocal::Draft { .. } => return Err(ToolError::stale()),
        };
        Some(local["agenda_id"].as_str().ok_or_else(ToolError::stale)?)
    } else {
        None
    };
    Ok(
        json!({"action":args.action,"id":id,"title":args.title,"start":start,"end":args.end,"completed":args.completed}),
    )
}

impl ToolHandler for Agenda {
    fn definition(&self) -> ToolDefinition {
        let fields = json!({"title":{"type":"string"},"anchor_ref":{"type":"string"},"offset_days":{"type":"integer"},"offset_minutes":{"type":"integer"},"start":{"type":"string","description":"北京时间 YYYY-MM-DDTHH:MM:SS"},"end":{"type":"string"}});
        let mut props = fields.clone();
        props["items"] = json!({"type":"array","minItems":1,"maxItems":1,"items":{"type":"object","required":["title"],"properties":fields,"additionalProperties":false}});
        props["action"] = json!({"enum":["create","update","delete","set_completion"]});
        props["target_ref"] = json!({"type":"string"});
        props["completed"] = json!({"type":"boolean"});
        ToolDefinition::new(
            "manage_agenda".try_into().unwrap(),
            "创建单条日程用 items，指定标题和 start 或 anchor_ref 加有符号偏移，省略 end 为待办。修改和删除用日程回执 target_ref，修改字段放顶层，完成状态用 completed。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":props}),
        )
    }
    fn plan(&self, value: Value) -> Result<CallPlan, ToolError> {
        let args = arguments(&value)?;
        let refs = args.target_ref.or(args.anchor_ref).into_iter().collect();
        let mut plan = plan(value, refs, vec![]);
        plan.mode = ExecutionMode::Mutating;
        Ok(plan)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        schedule::revalidate(ctx, record)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let request = request(call)?;
            let mut actions = call.context.host_prepare(request.clone(), None).await?;
            let [action] = actions.as_mut_slice() else {
                return Err(ToolError::unavailable());
            };
            if action
                .resource
                .as_ref()
                .is_none_or(|token| token.0.is_empty())
                || ["action", "id", "completed"]
                    .iter()
                    .any(|field| request[field] != action.local[field])
                || ["title", "start", "end"]
                    .iter()
                    .any(|field| !request[field].is_null() && request[field] != action.local[field])
            {
                return Err(ToolError::unavailable());
            }
            action.canonical_object_key = json!([
                "agenda",
                request["id"].as_str().map_or_else(
                    || json!([request["title"], request["start"], request["end"]]),
                    |id| json!(id)
                )
            ])
            .to_string();
            action.effect_key = json!([
                request["action"],
                action.local["title"],
                action.local["start"],
                action.local["end"],
                request["completed"]
            ])
            .to_string();
            Ok(actions)
        })
    }
    fn check<'call>(
        &'call self,
        ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        Box::pin(async move {
            let result: Value =
                facts(ctx, json!({"kind":"check_agenda","agenda":clue.local})).await?;
            let id = result["agenda_id"]
                .as_str()
                .ok_or_else(ToolError::unavailable)?;
            Ok(CheckOutcome::Verified(Receipt {
                start: parse(&result["start"])?,
                end: parse(&result["end"])?,
                date: None,
                local: json!({"agenda_id":id}),
            }))
        })
    }
}
