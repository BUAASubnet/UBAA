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

pub(super) struct Schedule;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    start_date: IsoDate,
    end_date: IsoDate,
    sources: Vec<String>,
    status: String,
}

#[derive(Deserialize)]
struct List {
    items: Vec<AssignmentRow>,
    missing_sources: Vec<String>,
    stale: bool,
}

#[derive(Deserialize)]
struct AssignmentRow {
    source: String,
    course_id: String,
    assignment_id: String,
    title: String,
    course: String,
    due: BeijingDateTime,
    status: String,
}

impl AssignmentRow {
    fn record(&self) -> RefRecord {
        let key = json!([self.source, self.course_id, self.assignment_id]).to_string();
        RefRecord::new(
            RefKind::Object("assignment".into()),
            key,
            OpaqueLocal::Object(
                json!({"source":self.source,"course_id":self.course_id,"assignment_id":self.assignment_id,"due":self.due}),
            ),
        )
    }
}

pub(super) fn revalidate<'call>(
    ctx: &'call TurnContext,
    record: &'call RefRecord,
) -> ToolFuture<'call, OpaqueLocal> {
    Box::pin(async move {
        if matches!(record.kind, RefKind::Receipt) {
            return Ok(record.local_payload.clone());
        }
        if record.kind != RefKind::Object("assignment".into()) {
            return Err(ToolError::stale());
        }
        let list: List = facts(ctx, json!({"kind":"assignments"})).await?;
        list.items
            .iter()
            .map(AssignmentRow::record)
            .find(|item| item.canonical_object_key == record.canonical_object_key)
            .map(|item| item.local_payload)
            .ok_or_else(ToolError::stale)
    })
}

impl ToolHandler for Schedule {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_schedule".try_into().unwrap(),
            "按北京时间截止日期查询作业，包含首尾两日。",
            json!({"type":"object","additionalProperties":false,"required":["start_date","end_date","sources","status"],"properties":{"start_date":{"type":"string","format":"date"},"end_date":{"type":"string","format":"date"},"sources":{"type":"array","items":{"enum":["assignments"]},"minItems":1,"maxItems":1},"status":{"enum":["pending","submitted","all"]}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Query = parse(&args)?;
        if query.start_date.as_str() > query.end_date.as_str()
            || query.sources != ["assignments"]
            || !matches!(query.status.as_str(), "pending" | "submitted" | "all")
        {
            return Err(invalid());
        }
        Ok(plan(
            args,
            vec![],
            vec![DataCategory::Daily("assignments".into())],
        ))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Query = parse(&call.arguments)?;
            let list: List = facts(call.context, json!({"kind":"assignments"})).await?;
            let mut items = vec![];
            let mut cards = vec![];
            let mut records = vec![];
            for item in list.items {
                let date = &item.due.as_str()[..10];
                if date < query.start_date.as_str()
                    || date > query.end_date.as_str()
                    || (query.status != "all" && query.status != item.status)
                {
                    continue;
                }
                let record = item.record();
                items.push(json!({
                    "ref":record.ref_id,"source":item.source,
                    "title":super::detail::external(&item.title),
                    "course":super::detail::external(&item.course),
                    "due":item.due,"status":item.status
                }));
                let label = match item.status.as_str() {
                    "pending" => "待提交",
                    "submitted" => "已提交",
                    _ => "未知",
                };
                cards.push(UiCard::Info {
                    title: item.title,
                    rows: vec![
                        ("课程".into(), item.course),
                        ("截止".into(), item.due.as_str().into()),
                        ("提交状态".into(), label.into()),
                    ],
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
