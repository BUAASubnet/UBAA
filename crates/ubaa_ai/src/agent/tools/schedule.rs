use super::{coverage, facts, invalid, parse, plan};
use crate::agent::{
    protocol::{BeijingDateTime, IsoDate, ToolError, ToolOutput, ToolProjection, UiCard},
    runtime::{
        CallPlan, DataCategory, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture,
        ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

use super::detail::external;
use chrono::NaiveDateTime;
pub(super) struct Schedule(pub bool);
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    start_date: IsoDate,
    end_date: IsoDate,
    sources: Option<Vec<String>>,
    status: Option<String>,
}

pub(super) fn occupied(beijing: bool) -> Vec<String> {
    let mut names = vec!["courses".into(), "exams".into(), "agenda".into()];
    if beijing {
        names.push("bookings".into());
    }
    names
}
pub(super) fn categories(sources: &[String]) -> Vec<DataCategory> {
    sources.iter().cloned().map(DataCategory::Daily).collect()
}
impl Schedule {
    fn query(&self, value: &Value) -> Result<Query, ToolError> {
        let mut query: Query = parse(value)?;
        let mut valid = occupied(self.0);
        valid.push("assignments".into());
        let sources = query.sources.get_or_insert_with(|| valid.clone());
        if query.start_date.as_str() > query.end_date.as_str()
            || sources.is_empty()
            || sources
                .iter()
                .enumerate()
                .any(|(index, name)| !valid.contains(name) || sources[..index].contains(name))
            || !matches!(
                query.status.as_deref(),
                None | Some(
                    "pending" | "submitted" | "all" | "scheduled" | "completed" | "unknown"
                )
            )
        {
            return Err(invalid());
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
        let (tag, key, local) = if matches!(self.source.as_str(), "spoc" | "judge") {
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
            }
            (
                self.source.as_str(),
                json!([self.source, id, self.time()]),
                local,
            )
        };
        let mut record = RefRecord::new(
            RefKind::Object(tag.into()),
            key.to_string(),
            OpaqueLocal::Object(local),
        );
        record
            .origin_categories
            .push(DataCategory::Daily(if tag == "assignment" {
                "assignments".into()
            } else {
                self.source.clone()
            }));
        Ok(record)
    }
}
pub(super) async fn timeline(
    ctx: &TurnContext,
    sources: &[String],
    start: &str,
    end: &str,
) -> Result<List, ToolError> {
    let mut list: List = facts(
        ctx,
        json!({"kind":"timeline","sources":sources,"start_date":start,"end_date":end}),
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
pub(super) fn revalidate<'call>(
    ctx: &'call TurnContext,
    record: &'call RefRecord,
) -> ToolFuture<'call, OpaqueLocal> {
    Box::pin(async move {
        let OpaqueLocal::Object(local) = &record.local_payload else {
            return Ok(record.local_payload.clone());
        };
        let list: List = if record.kind == RefKind::Object("assignment".into()) {
            facts(ctx, json!({"kind":"assignments"})).await?
        } else {
            let source = local["source"].as_str().ok_or_else(ToolError::stale)?;
            let day = &local["start"]
                .as_str()
                .or(local["due"].as_str())
                .ok_or_else(ToolError::stale)?[..10];
            timeline(ctx, &[source.into()], day, day).await?
        };
        list.items
            .iter()
            .filter_map(|row| row.record().ok())
            .find(|item| item.canonical_object_key == record.canonical_object_key)
            .map(|item| item.local_payload)
            .ok_or_else(ToolError::stale)
    })
}
impl ToolHandler for Schedule {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_schedule".try_into().unwrap(),
            "按北京时间查询时间轴，日期含首尾。默认查询当前校区所有来源。",
            json!({"type":"object","additionalProperties":false,"required":["start_date","end_date"],"properties":{"start_date":{"type":"string","format":"date"},"end_date":{"type":"string","format":"date"},"sources":{"type":"array","minItems":1,"uniqueItems":true,"items":{"enum":["courses","exams","assignments","agenda","bookings"]}},"status":{"enum":["pending","submitted","scheduled","completed","unknown","all"]}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query = self.query(&args)?;
        Ok(plan(args, vec![], categories(&query.sources.unwrap())))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query = self.query(&call.arguments)?;
            let mut sources = query.sources.unwrap();
            let assignments = sources.iter().any(|name| name == "assignments");
            sources.retain(|name| name != "assignments");
            let start = query.start_date.as_str();
            let end = query.end_date.as_str();
            let mut list = if sources.is_empty() {
                List::default()
            } else {
                match timeline(call.context, &sources, start, end).await {
                    Ok(data) => data,
                    Err(_) if assignments => List {
                        missing_sources: sources.clone(),
                        ..List::default()
                    },
                    Err(error) => return Err(error),
                }
            };
            if assignments {
                match facts::<List>(call.context, json!({"kind":"assignments"})).await {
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
                    Err(_) if !sources.is_empty() => {
                        list.missing_sources.push("assignments".into());
                    }
                    Err(error) => return Err(error),
                }
            }
            list.items
                .sort_by(|left, right| left.time().cmp(&right.time()));
            let mut items = vec![];
            let mut cards = vec![];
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
                items.push(json!({"ref":record.ref_id,"source":row.source,"title":external(&row.title),"course":row.course.as_deref().map(external),"location":row.location.as_deref().map(external),"start":row.start,"end":row.end,"due":row.due,"status":row.status}));
                let mut rows = vec![];
                for (label, value) in [
                    ("课程", row.course),
                    ("地点", row.location),
                    ("开始", row.start.map(|time| time.as_str().into())),
                    ("结束", row.end.map(|time| time.as_str().into())),
                    ("截止", row.due.map(|time| time.as_str().into())),
                ] {
                    if let Some(value) = value {
                        rows.push((label.into(), value));
                    }
                }
                rows.push((
                    "状态".into(),
                    match row.status.as_str() {
                        "pending" => "待办",
                        "submitted" => "已提交",
                        "scheduled" => "已安排",
                        "completed" => "已完成",
                        _ => "未知",
                    }
                    .into(),
                ));
                cards.push(UiCard::Info {
                    title: row.title,
                    rows,
                });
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
            projection.ui_cards = cards;
            projection.local_refs = records;
            Ok(projection)
        })
    }
}
