use super::{
    coverage,
    free_slots::{conflicts, times},
    invalid, parse,
    schedule::{occupied, timeline},
};
use crate::agent::{
    protocol::{BeijingDateTime, RefId, ToolError, ToolOutput, ToolProjection, UiCard},
    runtime::{DraftItem, ExecutionMode, Invocation, OpaqueLocal, TurnContext},
};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashSet;
use ubaa_tools::backend::{AgendaAction, AgendaChange};
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Plan {
    action: String,
    items: Option<Vec<Item>>,
    draft_ref: Option<RefId>,
    selected_item_refs: Option<Vec<RefId>>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    #[serde(default)]
    all_day: bool,
    title: String,
    start: BeijingDateTime,
    end: BeijingDateTime,
}
pub(super) fn validate(value: &Value) -> Result<(Vec<RefId>, ExecutionMode), ToolError> {
    if value["action"] == "draft"
        && value["items"].as_array().is_some_and(|items| {
            items
                .iter()
                .any(|item| item["start"].is_null() || item["end"].is_null())
        })
    {
        return Err(ToolError::new(
            crate::agent::protocol::ErrorCode::InvalidArgs,
            "draft 每项须同时传 start 和 end。待办请直接用 action: create，传 title 和 start，省略 end。",
        ));
    }
    let args: Plan = parse(value)?;
    let mode = match args.action.as_str() {
        "create" if args.draft_ref.is_some() && args.items.is_none() => ExecutionMode::Mutating,
        "draft"
            if args.draft_ref.is_none()
                && args.selected_item_refs.is_none()
                && args.items.as_ref().is_some_and(|items| !items.is_empty()) =>
        {
            ExecutionMode::ReadOnly
        }
        _ => return Err(invalid()),
    };
    for item in args.items.iter().flatten() {
        item.validate()?;
    }
    Ok((args.draft_ref.into_iter().collect(), mode))
}
impl Item {
    fn validate(&self) -> Result<(), ToolError> {
        if self.title.trim().is_empty() {
            return Err(invalid());
        }
        super::agenda::validate_day(
            self.all_day,
            Some(self.start.as_str()),
            Some(self.end.as_str()),
        )?;
        times(self.start.as_str(), self.end.as_str())?;
        Ok(())
    }
}
impl From<&DraftItem> for Item {
    fn from(row: &DraftItem) -> Self {
        Self {
            all_day: row.all_day,
            title: row.title.clone(),
            start: row.start.clone(),
            end: row.end.clone(),
        }
    }
}
fn resolve(call: &Invocation<'_>) -> Result<Vec<Item>, ToolError> {
    let args: Plan = parse(&call.arguments)?;
    if let Some(items) = args.items {
        return Ok(items);
    }
    let OpaqueLocal::Draft { items, .. } = &call.records[0].local_payload else {
        return Err(ToolError::stale());
    };
    let mut keep = HashSet::new();
    if let Some(ids) = args.selected_item_refs {
        if ids.is_empty() {
            return Err(invalid());
        }
        for id in ids {
            if !items.iter().any(|row| row.item_ref == id) || !keep.insert(id) {
                return Err(invalid());
            }
        }
    }
    Ok(items
        .iter()
        .filter(|row| keep.is_empty() || keep.contains(&row.item_ref))
        .map(Item::from)
        .collect())
}
pub(super) fn requests(call: &Invocation<'_>) -> Result<Vec<AgendaChange>, ToolError> {
    Ok(resolve(call)?
        .into_iter()
        .map(|item| {
            let mut change = AgendaChange::new(AgendaAction::Create);
            change.all_day = Some(item.all_day);
            change.title = Some(item.title);
            change.start = Some(item.start.as_str().to_owned());
            change.end = Some(item.end.as_str().to_owned());
            change
        })
        .collect())
}
async fn check(
    ctx: &TurnContext,
    items: &[Item],
) -> Result<ubaa_tools::backend::Timeline, ToolError> {
    let first = items
        .iter()
        .map(|item| item.start.as_str())
        .min()
        .ok_or_else(invalid)?;
    let last = items
        .iter()
        .map(|item| item.end.as_str())
        .max()
        .ok_or_else(invalid)?;
    timeline(ctx, &occupied(), &first[..10], &last[..10]).await
}
pub(super) async fn preview(call: &Invocation<'_>) -> Result<ToolProjection, ToolError> {
    let rows = resolve(call)?;
    let list = check(call.context, &rows).await?;
    let mut records = vec![];
    let mut items = vec![];
    let mut view = vec![];
    for (index, row) in rows.iter().enumerate() {
        let mut overlap = conflicts(&list, times(row.start.as_str(), row.end.as_str())?);
        for (other, peer) in rows.iter().enumerate() {
            if other != index
                && ubaa_tools::snapshot::overlaps(
                    (peer.start.as_str(), peer.end.as_str()),
                    (row.start.as_str(), row.end.as_str()),
                )
            {
                overlap.push(peer.title.clone());
            }
        }
        if list.stale || !list.missing_sources.is_empty() {
            overlap.push("部分占用资料未核实".into());
        }
        let record = call.context.draft_item(row.start.as_str().into())?;
        let item_ref = record.ref_id.clone();
        records.push(record);
        view.push(json!({"item_ref":item_ref,"all_day":row.all_day,"title":row.title,"start":row.start,"end":row.end,"conflicts":overlap}));
        items.push(DraftItem {
            item_ref,
            all_day: row.all_day,
            title: row.title.clone(),
            start: row.start.clone(),
            end: row.end.clone(),
            conflicts: overlap,
        });
    }
    let draft = call.context.draft_record(items.clone())?;
    let draft_ref = draft.ref_id.clone();

    records.push(draft);
    let mut output = ToolOutput::ok(json!({"draft_ref":draft_ref,"items":view}));
    output.coverage = Some(coverage(false, list.missing_sources, list.stale, false));
    let mut result = ToolProjection::new(output)?;
    result.local_refs = records;
    result.ui_cards.push(UiCard::Draft { draft_ref, items });
    Ok(result)
}
