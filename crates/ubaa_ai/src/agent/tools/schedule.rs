use super::{coverage, invalid, parse, plan};
use crate::agent::runtime::LocalObject;
use crate::agent::{
    protocol::{IsoDate, ToolError, ToolOutput, ToolProjection},
    runtime::{
        CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::{Timeline, TimelineQuery, TimelineRow};

pub(super) struct Schedule;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    start_date: IsoDate,
    end_date: IsoDate,
    sources: Option<Vec<String>>,
    status: Option<String>,
}

pub(super) fn occupied() -> Vec<String> {
    ["courses", "exams", "agenda", "bookings"]
        .map(String::from)
        .into()
}
pub(super) fn range(start: &IsoDate, end: &IsoDate) -> String {
    if start == end {
        start.as_str().into()
    } else {
        format!("{} 至 {}", start.as_str(), end.as_str())
    }
}
impl Schedule {
    fn query(value: &Value) -> Result<Query, ToolError> {
        let mut query: Query = parse(value)?;
        let mut valid = occupied();
        valid.push("assignments".into());
        let sources = query.sources.get_or_insert_with(|| valid.clone());
        if query.start_date.as_str() > query.end_date.as_str() {
            return Err(super::invalid_arg("start_date 不能晚于 end_date"));
        }
        if sources.is_empty()
            || sources
                .iter()
                .enumerate()
                .any(|(index, name)| !valid.contains(name) || sources[..index].contains(name))
        {
            return Err(super::invalid_detail(format!(
                "sources 不能为空或重复，可选：{}",
                valid.join("、")
            )));
        }
        if !matches!(
            query.status.as_deref(),
            None | Some(
                "pending" | "submitted" | "all" | "scheduled" | "completed" | "unknown" | "hidden"
            )
        ) {
            return Err(super::invalid_arg(
                "status 可选：pending、submitted、all、scheduled、completed、unknown、hidden",
            ));
        }
        Ok(query)
    }
}
fn record(row: &TimelineRow) -> Result<RefRecord, ToolError> {
    let (tag, key, local) = if matches!(row.source.as_str(), "spoc" | "judge") {
        let course = row.course_id.as_ref().ok_or_else(ToolError::unavailable)?;
        let id = row
            .assignment_id
            .as_ref()
            .ok_or_else(ToolError::unavailable)?;
        (
            "assignment",
            json!([row.source, course, id]),
            LocalObject::Assignment(Box::new(row.clone())),
        )
    } else {
        let id = row.id.as_ref().ok_or_else(ToolError::unavailable)?;
        if row.source == "agenda" && row.rrule.is_some() && row.occurrence_start.is_none() {
            return Err(ToolError::unavailable());
        }
        (
            row.source.as_str(),
            json!([
                row.source,
                id,
                row.occurrence_start.as_deref().or(row.time())
            ]),
            LocalObject::Agenda(Box::new(row.clone())),
        )
    };
    Ok(RefRecord::new(
        RefKind::Object(tag.into()),
        key.to_string(),
        OpaqueLocal::Object(local),
    ))
}
pub(super) async fn timeline(
    ctx: &TurnContext,
    sources: &[String],
    start: &str,
    end: &str,
) -> Result<Timeline, ToolError> {
    timeline_rows(ctx, sources, start, end, false).await
}
async fn timeline_rows(
    ctx: &TurnContext,
    sources: &[String],
    start: &str,
    end: &str,
    hidden: bool,
) -> Result<Timeline, ToolError> {
    let mut list = ctx
        .read_timeline(TimelineQuery {
            start_date: start.parse().map_err(|_| invalid())?,
            end_date: end.parse().map_err(|_| invalid())?,
            sources: sources.to_vec(),
            hidden_only: Some(hidden),
        })
        .await?;
    let midnight = format!("{start}T00:00:00");
    list.items.retain(|row| {
        sources.contains(&row.source)
            && row.time().and_then(|at| at.get(..10)).is_some_and(|date| {
                date <= end
                    && (date >= start
                        || row
                            .end
                            .as_ref()
                            .is_some_and(|until| until.as_str() > midnight.as_str()))
            })
    });
    Ok(list)
}
impl ToolHandler for Schedule {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "agenda_schedule".try_into().unwrap(),
            "按北京时间查询时间轴，日期含首尾。默认查询当前校区所有来源。用 status=hidden 查找本机已隐藏的校内日程。",
            json!({"type":"object","additionalProperties":false,"required":["start_date","end_date"],"properties":{"start_date":{"type":"string","format":"date"},"end_date":{"type":"string","format":"date"},"sources":{"type":"array","minItems":1,"uniqueItems":true,"items":{"enum":["courses","exams","assignments","agenda","bookings"]}},"status":{"enum":["pending","submitted","scheduled","completed","unknown","hidden","all"]}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query = Self::query(&args)?;
        let title = match query.sources.as_deref() {
            Some([source]) if source == "assignments" => "查询作业",
            Some([source]) if source == "courses" => "查询课表",
            Some([source]) if source == "exams" => "查询考试安排",
            Some([source]) if source == "bookings" => "查询预约安排",
            _ => "查询日程安排",
        };
        let mut result = plan(args, vec![], title);
        result.summary = Some(range(&query.start_date, &query.end_date));
        Ok(result)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query = Self::query(&call.arguments)?;
            let mut sources = query.sources.unwrap();
            let assignments = sources.iter().any(|name| name == "assignments");
            sources.retain(|name| name != "assignments");
            let start = query.start_date.as_str();
            let end = query.end_date.as_str();
            let mut list = if sources.is_empty() {
                Timeline::default()
            } else {
                match timeline_rows(
                    call.context,
                    &sources,
                    start,
                    end,
                    query.status.as_deref() == Some("hidden"),
                )
                .await
                {
                    Ok(data) => data,
                    Err(error) if error.code != crate::agent::protocol::ErrorCode::Unavailable => {
                        return Err(error);
                    }
                    Err(_) if assignments => Timeline {
                        missing_sources: sources.clone(),
                        ..Timeline::default()
                    },
                    Err(error) => return Err(error),
                }
            };
            if assignments && query.status.as_deref() != Some("hidden") {
                match call.context.read_assignments().await {
                    Ok(data) => list.merge_assignments(data, start, end),
                    Err(error) if error.code != crate::agent::protocol::ErrorCode::Unavailable => {
                        return Err(error);
                    }
                    Err(_) if !sources.is_empty() => {
                        list.missing_sources.push("assignments".into());
                    }
                    Err(error) => return Err(error),
                }
            }
            list.items
                .sort_by(|left, right| left.time().cmp(&right.time()));
            let mut items = vec![];
            let mut records = vec![];
            for row in list.items {
                if query
                    .status
                    .as_ref()
                    .is_some_and(|status| status != "all" && *status != row.status)
                {
                    continue;
                }
                let record = record(&row)?;
                items.push(json!({"ref":record.ref_id,"all_day":row.all_day,"rrule":row.rrule,"source":row.source,"title":row.title,"course":row.course,"location":row.location,"note":row.note,"start":row.start,"end":row.end,"due":row.due,"status":row.status}));
                records.push(record);
            }
            let mut output = ToolOutput::ok(json!({"items":items}));
            output.coverage = Some(coverage(
                items.is_empty(),
                list.missing_sources,
                list.stale,
                false,
            ));
            let mut projection = ToolProjection::new(output)?;
            projection.local_refs = records;
            Ok(projection)
        })
    }
}
