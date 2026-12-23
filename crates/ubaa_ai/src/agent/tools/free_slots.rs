use super::{
    coverage, invalid, parse, plan,
    schedule::{self, occupied},
};
use crate::agent::runtime::LocalObject;
use crate::agent::{
    protocol::{
        BeijingDateTime, ClockTime, IsoDate, PositiveMinutes, ToolError, ToolOutput, ToolProjection,
    },
    runtime::{CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler},
};
use chrono::{NaiveDate, NaiveDateTime, NaiveTime, TimeDelta};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::{Timeline, TimelineRow};
use ubaa_tools::snapshot::free_intervals;

pub(super) struct Slots(pub bool);
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    start_date: IsoDate,
    end_date: IsoDate,
    start_time: Option<ClockTime>,
    end_time: Option<ClockTime>,
    min_duration_minutes: Option<PositiveMinutes>,
    candidate_slots: Option<Vec<Candidate>>,
    campus: Option<String>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Candidate {
    start: BeijingDateTime,
    end: BeijingDateTime,
}
type Span = (NaiveDateTime, NaiveDateTime);
fn clock(value: Option<&ClockTime>) -> Result<NaiveTime, ToolError> {
    value.map_or(Ok(NaiveTime::MIN), |time| {
        NaiveTime::parse_from_str(time.as_str(), "%H:%M").map_err(|_| invalid())
    })
}
impl Query {
    fn windows(&self) -> Result<Vec<Span>, ToolError> {
        let mut day = self
            .start_date
            .as_str()
            .parse::<NaiveDate>()
            .map_err(|_| invalid())?;
        let last = self
            .end_date
            .as_str()
            .parse::<NaiveDate>()
            .map_err(|_| invalid())?;
        let left = clock(self.start_time.as_ref())?;
        let right = clock(self.end_time.as_ref())?;
        if day > last || self.end_time.is_some() && left >= right {
            return Err(super::invalid_arg(
                "start_date 不能晚于 end_date，start_time 必须早于 end_time",
            ));
        }
        let mut windows = vec![];
        while day <= last {
            let next = day.succ_opt().ok_or_else(invalid)?;
            windows.push((
                day.and_time(left),
                if self.end_time.is_none() { next } else { day }.and_time(right),
            ));
            day = next;
        }
        if let Some(slots) = &self.candidate_slots {
            if slots.is_empty() {
                return Err(super::invalid_arg(
                    "candidate_slots 不能为空，请提供候选时段或省略该参数",
                ));
            }
            return slots
                .iter()
                .map(|slot| {
                    let (start, end) = times(slot.start.as_str(), slot.end.as_str())?;
                    if !windows
                        .iter()
                        .any(|&(left, right)| left <= start && end <= right)
                    {
                        return Err(super::invalid_arg(
                            "candidate_slots 中的每个时段都必须在查询日期和每日时间范围内",
                        ));
                    }
                    Ok((start, end))
                })
                .collect();
        }
        Ok(windows)
    }
}
pub(super) fn times(start: &str, end: &str) -> Result<Span, ToolError> {
    if start >= end {
        return Err(super::invalid_arg(
            "start 必须早于 end，使用北京时间 YYYY-MM-DDTHH:MM:SS",
        ));
    }
    Ok((
        start.parse().map_err(|_| invalid())?,
        end.parse().map_err(|_| invalid())?,
    ))
}
pub(super) fn conflicts(list: &Timeline, (start, end): Span) -> Vec<String> {
    list.items
        .iter()
        .filter(|row| {
            row.span()
                .is_some_and(|span| ubaa_tools::snapshot::overlaps(span, (start, end)))
        })
        .map(|row| row.title.clone())
        .collect()
}
fn stamp(time: NaiveDateTime) -> String {
    time.format("%Y-%m-%dT%H:%M:%S").to_string()
}
fn project(query: &Query, list: &Timeline) -> Result<ToolProjection, ToolError> {
    let mut busy: Vec<_> = list.items.iter().filter_map(TimelineRow::span).collect();
    busy.sort_unstable();
    let minimum = TimeDelta::minutes(
        query
            .min_duration_minutes
            .map_or(1, |value| i64::from(value.0.get())),
    );
    let mut slots = vec![];
    let mut candidates = vec![];
    let mut records = vec![];
    for (start, end) in query.windows()? {
        let gaps = if query.candidate_slots.is_some() {
            let overlap = conflicts(list, (start, end));
            let fits = overlap.is_empty() && end - start >= minimum;
            candidates.push(json!({"start":stamp(start),"end":stamp(end),"duration_minutes":(end-start).num_minutes(),"conflicts":overlap,"fits":fits}));
            if !fits {
                continue;
            }
            vec![(start, end)]
        } else {
            free_intervals(start, end, busy.iter().copied(), minimum)
        };
        for (left, right) in gaps {
            let mut slot = json!({"start":stamp(left),"end":stamp(right),"duration_minutes":(right-left).num_minutes()});
            let record = RefRecord::new(
                RefKind::Object("slot".into()),
                json!([slot["start"], slot["end"]]).to_string(),
                OpaqueLocal::Object(LocalObject::Slot { start: stamp(left) }),
            );
            slot["ref"] = json!(record.ref_id);
            records.push(record);
            slots.push(slot);
        }
    }
    let mut output = ToolOutput::ok(json!({"slots":slots,"candidate_slots":candidates}));
    output.coverage = Some(coverage(
        slots.is_empty() && candidates.is_empty(),
        list.missing_sources.clone(),
        list.stale,
        false,
    ));
    let mut projection = ToolProjection::new(output)?;
    projection.local_refs = records;
    Ok(projection)
}
impl ToolHandler for Slots {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "agenda_free_slots".try_into().unwrap(),
            "按账号校区查询每日空档或核验候选时段。日期含首尾，时间 HH:MM，候选用北京时间 YYYY-MM-DDTHH:MM:SS。资料不全时只反映已知占用。",
            json!({"type":"object","required":["start_date","end_date"],"additionalProperties":false,"properties":{"start_date":{"type":"string","format":"date"},"end_date":{"type":"string","format":"date"},"start_time":{"type":"string"},"end_time":{"type":"string"},"min_duration_minutes":{"type":"integer","minimum":1},"campus":{"enum":["beijing","hangzhou"]},"candidate_slots":{"type":"array","minItems":1,"items":{"type":"object","required":["start","end"],"additionalProperties":false,"properties":{"start":{"type":"string"},"end":{"type":"string"}}}}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Query = parse(&args)?;
        if query
            .campus
            .as_deref()
            .is_some_and(|name| name != if self.0 { "beijing" } else { "hangzhou" })
        {
            return Err(super::invalid_arg(
                "campus 必须与账号校区一致（beijing 或 hangzhou），也可省略",
            ));
        }
        query.windows()?;
        let mut result = plan(args, vec![], "查找空闲时段");
        result.summary = Some(schedule::range(&query.start_date, &query.end_date));
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Query = parse(&call.arguments)?;
            let sources = occupied();
            let list = schedule::timeline(
                call.context,
                &sources,
                query.start_date.as_str(),
                query.end_date.as_str(),
            )
            .await?;
            project(&query, &list)
        })
    }
}
