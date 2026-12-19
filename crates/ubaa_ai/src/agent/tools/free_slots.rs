use super::{
    coverage, invalid, parse, plan,
    schedule::{self, List, occupied},
};
use crate::agent::{
    protocol::{
        BeijingDateTime, ClockTime, IsoDate, PositiveMinutes, ToolError, ToolOutput, ToolProjection,
    },
    runtime::{
        CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use chrono::{NaiveDate, NaiveDateTime, NaiveTime, TimeDelta};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::campus::free_intervals;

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
            return Err(invalid());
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
                return Err(invalid());
            }
            return slots
                .iter()
                .map(|slot| {
                    let (start, end) = times(&slot.start, &slot.end)?;
                    if !windows
                        .iter()
                        .any(|&(left, right)| left <= start && end <= right)
                    {
                        return Err(invalid());
                    }
                    Ok((start, end))
                })
                .collect();
        }
        Ok(windows)
    }
}
pub(super) fn times(start: &BeijingDateTime, end: &BeijingDateTime) -> Result<Span, ToolError> {
    if start.as_str() >= end.as_str() {
        return Err(invalid());
    }
    Ok((
        start.as_str().parse().map_err(|_| invalid())?,
        end.as_str().parse().map_err(|_| invalid())?,
    ))
}
pub(super) fn conflicts(list: &List, (start, end): Span) -> Vec<String> {
    list.items
        .iter()
        .filter(|row| {
            row.span()
                .is_some_and(|span| ubaa_tools::campus::overlaps(span, (start, end)))
        })
        .map(|row| super::detail::external(&row.title))
        .collect()
}
fn stamp(time: NaiveDateTime) -> String {
    time.format("%Y-%m-%dT%H:%M:%S").to_string()
}
fn project(query: &Query, list: &List) -> Result<ToolProjection, ToolError> {
    let mut busy: Vec<_> = list.items.iter().filter_map(schedule::Row::span).collect();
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
                OpaqueLocal::Object(slot.clone()),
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
pub(super) async fn recheck(
    ctx: &TurnContext,
    record: &RefRecord,
    beijing: bool,
) -> Result<OpaqueLocal, ToolError> {
    let OpaqueLocal::Object(local) = &record.local_payload else {
        return Err(ToolError::stale());
    };
    let candidate: Candidate = parse(&json!({"start":local["start"],"end":local["end"]}))?;
    let day = &candidate.start.as_str()[..10];
    let list = schedule::timeline(ctx, &occupied(beijing), day, day).await?;
    if list.stale
        || !list.missing_sources.is_empty()
        || !conflicts(&list, times(&candidate.start, &candidate.end)?).is_empty()
    {
        return Err(ToolError::stale());
    }
    Ok(record.local_payload.clone())
}
impl ToolHandler for Slots {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "find_free_slots".try_into().unwrap(),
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
            return Err(invalid());
        }
        query.windows()?;
        let mut result = plan(args, vec![], "查找空闲时段");
        result.summary = Some(schedule::range(&query.start_date, &query.end_date));
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Query = parse(&call.arguments)?;
            let sources = occupied(self.0);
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
