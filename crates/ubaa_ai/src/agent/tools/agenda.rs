use super::{invalid, parse, plan};
use crate::agent::runtime::LocalObject;
use crate::agent::{
    protocol::{BeijingDateTime, RefId, ToolError},
    runtime::{
        CallPlan, ExecutionMode, Invocation, OpaqueLocal, PreparedAction, RefRecord, ToolFuture,
        ToolHandler,
    },
};
use chrono::{NaiveDateTime, TimeDelta};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::{AgendaAction, AgendaChange, AgendaScope, CampusWrite};

pub(super) enum Agenda {
    Manage,
    Overlay,
}

#[derive(Clone, Copy, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "snake_case")]
enum ItemKind {
    Task,
    Event,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Args {
    action: AgendaAction,
    kind: Option<ItemKind>,
    target_ref: Option<RefId>,
    course_ref: Option<RefId>,
    completed: Option<bool>,
    location: Option<String>,
    note: Option<String>,
    all_day: Option<bool>,
    rrule: Option<String>,
    scope: Option<AgendaScope>,
    title: Option<String>,
    due: Option<BeijingDateTime>,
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

impl Args {
    fn has_content(&self) -> bool {
        self.title.is_some()
            || self.kind.is_some()
            || self.course_ref.is_some()
            || self.all_day.is_some()
            || self.rrule.is_some()
            || self.due.is_some()
            || self.start.is_some()
            || self.end.is_some()
            || self.anchor_ref.is_some()
            || self.offset_days.is_some()
            || self.offset_minutes.is_some()
            || self.location.is_some()
            || self.note.is_some()
    }
}

fn arguments(value: &Value) -> Result<Args, ToolError> {
    let args: Args = parse(value)?;
    let empty = !args.has_content();
    let anchor = args.anchor_ref.is_some();
    let offset = args.offset_days.is_some() || args.offset_minutes.is_some();
    if args
        .rrule
        .as_ref()
        .is_some_and(|rule| rule.trim().is_empty())
        || (args.scope.is_some()
            && !matches!(args.action, AgendaAction::Update | AgendaAction::Delete))
        || (args.scope == Some(AgendaScope::This) && args.rrule.is_some())
    {
        return Err(super::invalid_arg(
            "scope 仅用于 update 或 delete，可选 this、this_and_future、all，this 不可修改 rrule",
        ));
    }
    if args.due.is_some() && args.start.is_some() {
        return Err(super::invalid_arg(
            "待办请传 due（截止时间），日程请传 start 和 end，不要同时传 due 和 start",
        ));
    }
    if (args.kind == Some(ItemKind::Task) || args.due.is_some())
        && (args.end.is_some() || args.all_day == Some(true))
    {
        return Err(super::invalid_arg(
            "待办仅设置截止时间 due，不要传 end 或 all_day",
        ));
    }
    if args.kind == Some(ItemKind::Event)
        && args.action == AgendaAction::Create
        && args.end.is_none()
    {
        return Err(super::invalid_arg(
            "时间段日程（kind=event）须同时传 start 和 end",
        ));
    }
    let valid = match args.action {
        AgendaAction::Create => {
            let has_time = args.due.is_some() || args.start.is_some();
            if !anchor {
                validate_day(
                    args.all_day == Some(true),
                    args.start.as_ref().map(BeijingDateTime::as_str),
                    args.end.as_ref().map(BeijingDateTime::as_str),
                )?;
            }
            args.target_ref.is_none()
                && args.title.is_some()
                && (anchor ^ has_time)
                && (anchor || !offset)
                && args.completed.is_none()
        }
        AgendaAction::Update => {
            args.target_ref.is_some() && !anchor && !offset && !empty && args.completed.is_none()
        }
        AgendaAction::SetOverlay | AgendaAction::ClearOverlay => {
            return Err(super::invalid_arg(
                "学校同步事项请用 agenda_overlay 设置或清除本机标记",
            ));
        }
        AgendaAction::Delete | AgendaAction::SetCompletion => {
            args.target_ref.is_some()
                && empty
                && (args.completed.is_some() == (args.action == AgendaAction::SetCompletion))
        }
    };
    if !valid
        || args
            .title
            .as_ref()
            .is_some_and(|title| title.trim().is_empty())
    {
        return Err(super::invalid_arg(
            "create 需要非空 title 和 due/start 或 anchor_ref 二选一，修改已有项需要 target_ref，set_completion 还需 completed",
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
        OpaqueLocal::Object(LocalObject::Agenda(row) | LocalObject::Assignment(row)) => row.time(),
        OpaqueLocal::Object(LocalObject::Slot { start }) => Some(start.as_str()),
        OpaqueLocal::Object(LocalObject::Space(space)) => Some(space.start.as_str()),
        OpaqueLocal::Object(_) => None,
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

fn find_record<'a>(records: &'a [RefRecord], id: &RefId) -> Result<&'a RefRecord, ToolError> {
    records
        .iter()
        .find(|record| &record.ref_id == id)
        .ok_or_else(ToolError::stale)
}

fn target(record: &RefRecord) -> Result<&ubaa_tools::backend::TimelineRow, ToolError> {
    match &record.local_payload {
        OpaqueLocal::Receipt(receipt) => receipt.agenda.as_deref().ok_or_else(ToolError::stale),
        OpaqueLocal::Object(LocalObject::Agenda(row) | LocalObject::Assignment(row)) => Ok(row),
        OpaqueLocal::Object(_) => Err(ToolError::stale()),
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Overlay {
    Set {
        target_ref: RefId,
        hidden: Option<bool>,
        note: Option<String>,
        completed: Option<bool>,
    },
    Clear {
        target_ref: RefId,
    },
}

impl Overlay {
    fn request(self, record: &RefRecord) -> Result<AgendaChange, ToolError> {
        let local = target(record)?;
        let mut change = match self {
            Self::Set {
                hidden,
                note,
                completed,
                ..
            } => {
                let mut change = AgendaChange::new(AgendaAction::SetOverlay);
                change.hidden = hidden;
                change.note = note;
                change.completed = completed;
                change
            }
            Self::Clear { .. } => AgendaChange::new(AgendaAction::ClearOverlay),
        };
        change.school_source = Some(local.school_source.clone().ok_or_else(ToolError::stale)?);
        change.id = Some(
            local
                .school_id
                .as_ref()
                .or(local.id.as_ref())
                .ok_or_else(ToolError::stale)?
                .clone(),
        );
        change.title = Some(local.title.clone());
        Ok(change)
    }
}

fn request(args: Args, records: &[RefRecord]) -> Result<AgendaChange, ToolError> {
    let start = if let Some(anchor_id) = &args.anchor_ref {
        Some(anchor_time(find_record(records, anchor_id)?, &args)?)
    } else {
        args.due.or(args.start).map(|date| date.as_str().to_owned())
    };
    if let (Some(start), Some(end)) = (&start, &args.end)
        && start.as_str() >= end.as_str()
    {
        return Err(invalid());
    }
    if args.action == AgendaAction::Create && args.anchor_ref.is_some() {
        validate_day(
            args.all_day == Some(true),
            start.as_deref(),
            args.end.as_ref().map(BeijingDateTime::as_str),
        )?;
    }
    let mut change = AgendaChange::new(args.action);
    change.title = args.title;
    change.start = start;
    change.end = args.end.map(|time| time.as_str().to_owned());
    change.completed = args.completed;
    change.all_day = args.all_day;
    change.rrule = args.rrule;
    change.scope = args.scope;
    change.location = args.location;
    change.note = args.note;
    if let Some(course_id) = &args.course_ref {
        let record = find_record(records, course_id)?;
        match &record.local_payload {
            OpaqueLocal::Object(LocalObject::Course { key, name }) => {
                change.course_key.clone_from(key);
                change.course_name = Some(name.clone());
            }
            _ => return Err(ToolError::stale()),
        }
    }
    if let Some(target_id) = &args.target_ref {
        let local = target(find_record(records, target_id)?)?;
        if local.school_source.is_some() || local.source != "agenda" {
            return Err(ToolError::stale());
        }
        change.id = Some(local.id.clone().ok_or_else(ToolError::stale)?);
        if args.action != AgendaAction::SetCompletion {
            if local.rrule.is_some() && args.scope.is_none() {
                return Err(super::invalid_arg(
                    "修改或删除重复日程必须指定 scope（this、this_and_future 或 all）",
                ));
            }
            if local.rrule.is_none() && args.scope.is_some() {
                return Err(super::invalid_arg("该项不是重复日程，不能传 scope"));
            }
        }
        change.occurrence_start.clone_from(&local.occurrence_start);
    }
    Ok(change)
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
        if matches!(self, Self::Overlay) {
            return ToolDefinition::new(
                "agenda_overlay".try_into().unwrap(),
                "仅修改学校同步事项的本机标记。set 至少传 hidden、note 或 completed 一项，备注传空串可清除；clear 清除全部标记。用 agenda_schedule(status=hidden) 找回已隐藏事项。",
                json!({"type":"object","additionalProperties":false,"required":["action","target_ref"],"properties":{
                    "action":{"enum":["set","clear"]},"target_ref":{"type":"string"},
                    "hidden":{"type":"boolean"},"note":{"type":"string"},"completed":{"type":"boolean"}
                }}),
            );
        }
        let mut fields = json!({
            "kind": {"enum": ["task", "event"], "description": "task 为截止型待办（传 due），event 为时间段日程（传 start 和 end）"},
            "title": {"type": "string"},
            "due": {"type": "string", "description": "待办截止时间，北京时间 YYYY-MM-DDTHH:MM:SS"},
            "start": {"type": "string", "description": "日程开始时间，北京时间 YYYY-MM-DDTHH:MM:SS"},
            "end": {"type": "string", "description": "日程结束时间，北京时间 YYYY-MM-DDTHH:MM:SS"},
            "course_ref": {"type": "string", "description": "可选，来自 academic_query(scope=courses) 的课程引用，将待办或日程关联到对应课程"},
            "location": {"type": "string", "description": "可选地点，更新时传空串可清除"},
            "note": {"type": "string", "description": "更新时传空串可清除备注"},
            "anchor_ref": {"type": "string"},
            "offset_days": {"type": "integer"},
            "offset_minutes": {"type": "integer"}
        });
        fields["all_day"] =
            json!({"type":"boolean","description":"全天日程起止均为北京时间零点，结束日不含在内"});
        fields["rrule"] = json!({"type":"string","description":"创建或更新的 RFC 5545 规则正文，如 FREQ=WEEKLY;COUNT=4。省略保留原规则"});
        let mut props = fields.clone();
        props["scope"] = json!({"enum":["this","this_and_future","all"],"description":"编辑或删除重复日程必填，all 修改系列首项"});
        props["items"] = json!({
            "type": "array",
            "minItems": 1,
            "description": "批量新建待办或日程时传入条目列表",
            "items": {"type": "object", "required": ["title"], "properties": fields, "additionalProperties": false}
        });
        props["action"] = json!({"enum":["create","update","delete","set_completion"]});
        props["target_ref"] = json!({"type":"string"});
        props["completed"] = json!({"type":"boolean"});
        ToolDefinition::new(
            "agenda_manage".try_into().unwrap(),
            "管理自建待办与日程。学校 SPOC、Judge 作业、课表与考试已自动同步。用户说“记一下/加待办/提醒”且给出内容与截止时间时，直接用 action=create、kind=task、title、due 新建待办。提到课程时先用 academic_query(scope=courses) 按关键词查找 course_ref。仅在缺少截止时间或要求核查时查作业，仅在要求安排时间段或避开冲突时用 agenda_free_slots 查空档并建 kind=event（start、end）。批量新建用 items，确认卡可勾选微调。修改、删除或标记完成用 target_ref，set_completion 需传 completed。学校事项用 agenda_overlay。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":props}),
        )
    }
    fn plan(&self, value: Value) -> Result<CallPlan, ToolError> {
        if matches!(self, Self::Overlay) {
            let target = match parse(&value)? {
                Overlay::Set {
                    hidden: None,
                    note: None,
                    completed: None,
                    ..
                } => return Err(super::invalid_arg("set 需指定 hidden、note 或 completed")),
                Overlay::Set { target_ref, .. } | Overlay::Clear { target_ref } => target_ref,
            };
            let mut result = plan(value, vec![target], "修改学校日程标记");
            result.mode = ExecutionMode::Mutating;
            return Ok(result);
        }
        let parsed = singles(&value)?;
        let mut refs = Vec::new();
        for args in &parsed {
            for id in [&args.target_ref, &args.anchor_ref, &args.course_ref]
                .into_iter()
                .flatten()
            {
                if !refs.contains(id) {
                    refs.push(id.clone());
                }
            }
        }
        let title = match value["action"].as_str() {
            Some("create") => {
                if parsed
                    .iter()
                    .all(|a| a.kind == Some(ItemKind::Task) || a.end.is_none())
                {
                    "新建待办"
                } else {
                    "新建日程"
                }
            }
            Some("delete") => "删除日程",
            Some("set_completion") => "更新完成状态",
            _ => "管理日程",
        };
        let mut result = plan(value, refs, title);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let requests = match self {
                Self::Manage => singles(&call.arguments)?
                    .into_iter()
                    .map(|args| request(args, &call.records))
                    .collect::<Result<Vec<_>, _>>()?,
                Self::Overlay => {
                    vec![parse::<Overlay>(&call.arguments)?.request(&call.records[0])?]
                }
            };
            let mut batch = Vec::with_capacity(requests.len());
            for request in requests {
                let key = json!([
                    "agenda",
                    request.school_source,
                    request.occurrence_start,
                    request.id.as_ref().map_or_else(
                        || json!([request.title, request.start, request.end]),
                        |id| json!(id)
                    )
                ])
                .to_string();
                let mut action = call
                    .context
                    .prepare_campus(CampusWrite::Agenda(request))
                    .await?;
                action.canonical_object_key = key;
                batch.push(action);
            }
            let changes = batch
                .iter()
                .map(|item| {
                    let CampusWrite::Agenda(change) =
                        &item.campus.as_ref().ok_or_else(invalid)?.command
                    else {
                        return Err(invalid());
                    };
                    Ok(change.clone())
                })
                .collect::<Result<Vec<_>, _>>()?;
            for (index, action) in batch.iter_mut().enumerate() {
                for (other, peer) in changes.iter().enumerate() {
                    if index != other {
                        action
                            .confirmation
                            .conflicts
                            .extend(changes[index].batch_conflicts(peer));
                    }
                }
                let local = &changes[index];
                action.effect_key = json!([
                    local.action,
                    local.title,
                    local.start,
                    local.end,
                    local.completed,
                    local.all_day.unwrap_or(false),
                    local.rrule,
                    local.scope,
                    local.hidden,
                    local.location,
                    local.note,
                    local.course_key,
                    local.course_name
                ])
                .to_string();
            }
            Ok(batch)
        })
    }
}
