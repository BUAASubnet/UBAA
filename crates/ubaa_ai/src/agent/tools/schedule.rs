use super::{coverage, facts, invalid, parse, plan};
use crate::agent::{
    protocol::{BeijingDateTime, IsoDate, ToolError, ToolOutput, ToolProjection},
    runtime::{
        CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::ReadQuery;

use super::detail::external;
use chrono::NaiveDateTime;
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
#[derive(Deserialize, Default)]
pub(super) struct List {
    pub items: Vec<Row>,
    pub missing_sources: Vec<String>,
    pub stale: bool,
}
#[derive(Deserialize)]
pub(super) struct Row {
    pub source: String,
    id: Option<String>,
    school_source: Option<String>,
    school_id: Option<String>,
    occurrence_start: Option<BeijingDateTime>,
    rrule: Option<String>,
    all_day: Option<bool>,
    course_id: Option<String>,
    assignment_id: Option<String>,
    pub title: String,
    course: Option<String>,
    location: Option<String>,
    start: Option<BeijingDateTime>,
    end: Option<BeijingDateTime>,
    due: Option<BeijingDateTime>,
    status: String,
}
impl Row {
    pub fn span(&self) -> Option<(NaiveDateTime, NaiveDateTime)> {
        if self.status == "completed" {
            return None;
        }
        let start = self.start.as_ref()?.as_str().parse().ok()?;
        let end = self.end.as_ref()?.as_str().parse().ok()?;
        (start < end).then_some((start, end))
    }
    fn time(&self) -> Option<&str> {
        self.due
            .as_ref()
            .or(self.start.as_ref())
            .map(BeijingDateTime::as_str)
    }
    fn record(&self) -> Result<RefRecord, ToolError> {
        let (tag, key, mut local) = if matches!(self.source.as_str(), "spoc" | "judge") {
            let course = self.course_id.as_ref().ok_or_else(ToolError::unavailable)?;
            let id = self
                .assignment_id
                .as_ref()
                .ok_or_else(ToolError::unavailable)?;
            (
                "assignment",
                json!([self.source, course, id]),
                json!({"source":self.source,"course_id":course,"assignment_id":id,"due":self.due}),
            )
        } else {
            let id = self.id.as_ref().ok_or_else(ToolError::unavailable)?;
            let mut local = json!({"source":self.source,"id":id,"start":self.start,"end":self.end,"due":self.due});
            if self.source == "agenda" {
                local["agenda_id"] = json!(id);
                if self.rrule.is_some() {
                    local["series_id"] = json!(id);
                    local["occurrence_start"] = json!(
                        self.occurrence_start
                            .as_ref()
                            .ok_or_else(ToolError::unavailable)?
                    );
                }
            }
            (
                self.source.as_str(),
                json!([
                    self.source,
                    id,
                    self.occurrence_start
                        .as_ref()
                        .map(BeijingDateTime::as_str)
                        .or(self.time())
                ]),
                local,
            )
        };
        if let Some(source) = &self.school_source {
            local["school_source"] = json!(source);
            local["school_id"] = json!(self.school_id.as_ref().or(self.id.as_ref()));
            local["title"] = json!(self.title);
        }
        Ok(RefRecord::new(
            RefKind::Object(tag.into()),
            key.to_string(),
            OpaqueLocal::Object(local),
        ))
    }
}
pub(super) async fn timeline(
    ctx: &TurnContext,
    sources: &[String],
    start: &str,
    end: &str,
) -> Result<List, ToolError> {
    timeline_rows(ctx, sources, start, end, false).await
}
async fn timeline_rows(
    ctx: &TurnContext,
    sources: &[String],
    start: &str,
    end: &str,
    hidden: bool,
) -> Result<List, ToolError> {
    let mut list: List = facts(
        ctx,
        ReadQuery::Timeline(ubaa_tools::backend::TimelineQuery {
            start_date: start.parse().map_err(|_| invalid())?,
            end_date: end.parse().map_err(|_| invalid())?,
            sources: sources.to_vec(),
            hidden_only: Some(hidden),
        }),
    )
    .await?;
    let midnight = format!("{start}T00:00:00");
    list.items.retain(|row| {
        sources.contains(&row.source)
            && row.time().is_some_and(|at| {
                &at[..10] <= end
                    && (&at[..10] >= start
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
            "get_schedule".try_into().unwrap(),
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
                List::default()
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
                    Err(_) if assignments => List {
                        missing_sources: sources.clone(),
                        ..List::default()
                    },
                    Err(error) => return Err(error),
                }
            };
            if assignments && query.status.as_deref() != Some("hidden") {
                match facts::<List>(call.context, ReadQuery::Assignments).await {
                    Ok(data) => {
                        list.items.extend(data.items.into_iter().filter(|item| {
                            matches!(item.source.as_str(), "spoc" | "judge")
                                && item
                                    .due
                                    .as_ref()
                                    .is_some_and(|due| (start..=end).contains(&&due.as_str()[..10]))
                        }));
                        list.stale |= data.stale;
                        list.missing_sources.extend(data.missing_sources);
                    }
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
                let record = row.record()?;
                items.push(json!({"ref":record.ref_id,"all_day":row.all_day,"rrule":row.rrule,"source":row.source,"title":external(&row.title),"course":row.course.as_deref().map(external),"location":row.location.as_deref().map(external),"start":row.start,"end":row.end,"due":row.due,"status":row.status}));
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
