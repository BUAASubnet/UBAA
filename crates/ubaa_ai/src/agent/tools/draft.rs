use super::{
    coverage,
    free_slots::{conflicts, times},
    invalid, parse,
    schedule::{List, occupied, timeline},
};
use crate::agent::{
    protocol::{BeijingDateTime, RefId, ToolError, ToolOutput, ToolProjection, UiCard},
    runtime::{DraftItem, ExecutionMode, Invocation, OpaqueLocal, RefRecord, TurnContext},
};
use chrono::{NaiveDateTime, TimeDelta};
use serde::Deserialize;
use serde_json::{Value, json};
use std::collections::HashSet;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Plan {
    action: String,
    items: Option<Vec<Item>>,
    draft_ref: Option<RefId>,
    overrides: Option<Vec<Change>>,
    selected_item_refs: Option<Vec<RefId>>,
    remove_refs: Option<Vec<RefId>>,
    add_items: Option<Vec<Item>>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    title: String,
    start: BeijingDateTime,
    end: BeijingDateTime,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Change {
    item_ref: RefId,
    title: Option<String>,
    start: Option<BeijingDateTime>,
    end: Option<BeijingDateTime>,
    offset_days: Option<i32>,
    offset_minutes: Option<i32>,
}
impl Change {
    fn apply(self, item: &mut Item) -> Result<(), ToolError> {
        let absolute = self.start.is_some() || self.end.is_some();
        let relative = self.offset_days.is_some() || self.offset_minutes.is_some();
        if absolute && relative || !absolute && !relative && self.title.is_none() {
            return Err(invalid());
        }
        if let Some(title) = self.title {
            item.title = title;
        }
        if let Some(start) = self.start {
            item.start = start;
        }
        if let Some(end) = self.end {
            item.end = end;
        }
        if relative {
            let minutes = i64::from(self.offset_days.unwrap_or(0)) * 1440
                + i64::from(self.offset_minutes.unwrap_or(0));
            let delta = TimeDelta::try_minutes(minutes).ok_or_else(invalid)?;
            for time in [&mut item.start, &mut item.end] {
                let shifted = time
                    .as_str()
                    .parse::<NaiveDateTime>()
                    .map_err(|_| invalid())?
                    .checked_add_signed(delta)
                    .ok_or_else(invalid)?;
                *time = shifted
                    .format("%Y-%m-%dT%H:%M:%S")
                    .to_string()
                    .try_into()
                    .map_err(|_| invalid())?;
            }
        }
        Ok(())
    }
}
pub(super) fn validate(value: &Value) -> Result<(Vec<RefId>, ExecutionMode), ToolError> {
    if value["action"] == "draft"
        && ["items", "add_items"].iter().any(|field| {
            value[field].as_array().is_some_and(|items| {
                items
                    .iter()
                    .any(|item| item["start"].is_null() || item["end"].is_null())
            })
        })
    {
        return Err(ToolError::new(
            crate::agent::protocol::ErrorCode::InvalidArgs,
            "draft 每项须同时传 start 和 end。待办请直接用 action: create，传 title 和 start，省略 end。",
        ));
    }
    let args: Plan = parse(value)?;
    let mode = match args.action.as_str() {
        "create"
            if args.draft_ref.is_some()
                && args.remove_refs.is_none()
                && args.add_items.is_none() =>
        {
            ExecutionMode::Mutating
        }
        "draft" if args.selected_item_refs.is_none() => ExecutionMode::ReadOnly,
        _ => return Err(invalid()),
    };
    if args.draft_ref.is_some() == args.items.is_some()
        || args.items.is_some()
            && (args.overrides.is_some() || args.remove_refs.is_some() || args.add_items.is_some())
        || args.items.as_ref().is_some_and(Vec::is_empty)
    {
        return Err(invalid());
    }
    for item in args.items.iter().chain(&args.add_items).flatten() {
        item.validate()?;
    }
    Ok((args.draft_ref.into_iter().collect(), mode))
}
impl Item {
    fn validate(&self) -> Result<(), ToolError> {
        if self.title.trim().is_empty() {
            return Err(invalid());
        }
        times(&self.start, &self.end)?;
        Ok(())
    }
}
impl From<&DraftItem> for Item {
    fn from(row: &DraftItem) -> Self {
        Self {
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
    let selected = args.selected_item_refs.is_some();
    let filter = args.selected_item_refs.or(args.remove_refs);
    let mut keep = HashSet::new();
    if let Some(ids) = filter {
        if ids.is_empty() {
            return Err(invalid());
        }
        for id in ids {
            if !items.iter().any(|row| row.item_ref == id) || !keep.insert(id) {
                return Err(invalid());
            }
        }
    }
    let mut rows: Vec<_> = items
        .iter()
        .filter(|row| keep.contains(&row.item_ref) == selected)
        .map(|row| (&row.item_ref, Item::from(row)))
        .collect();
    let mut changed = HashSet::new();
    for change in args.overrides.unwrap_or_default() {
        let (id, item) = rows
            .iter_mut()
            .find(|(id, _)| **id == change.item_ref)
            .ok_or_else(invalid)?;
        if !changed.insert(*id) {
            return Err(invalid());
        }
        change.apply(item)?;
        item.validate()?;
    }
    let result: Vec<_> = rows
        .into_iter()
        .map(|(_, item)| item)
        .chain(args.add_items.unwrap_or_default())
        .collect();
    if result.is_empty() {
        return Err(invalid());
    }
    Ok(result)
}
pub(super) fn requests(call: &Invocation<'_>) -> Result<Vec<Value>, ToolError> {
    Ok(resolve(call)?
        .into_iter()
        .map(|item| json!({"action":"create","title":item.title,"start":item.start,"end":item.end}))
        .collect())
}
async fn check(ctx: &TurnContext, items: &[Item], beijing: bool) -> Result<List, ToolError> {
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
    timeline(ctx, &occupied(beijing), &first[..10], &last[..10]).await
}
pub(super) async fn revalidate(
    ctx: &TurnContext,
    record: &RefRecord,
    beijing: bool,
) -> Result<OpaqueLocal, ToolError> {
    let OpaqueLocal::Draft { draft_ref, items } = &record.local_payload else {
        return Err(ToolError::stale());
    };
    let rows: Vec<_> = items.iter().map(Item::from).collect();
    let list = check(ctx, &rows, beijing).await?;
    let mut updated = items.clone();
    for row in &mut updated {
        row.conflicts = conflicts(&list, times(&row.start, &row.end)?);
    }
    Ok(OpaqueLocal::Draft {
        draft_ref: draft_ref.clone(),
        items: updated,
    })
}
pub(super) async fn preview(
    call: &Invocation<'_>,
    beijing: bool,
) -> Result<ToolProjection, ToolError> {
    let rows = resolve(call)?;
    let list = check(call.context, &rows, beijing).await?;
    let mut records = vec![];
    let mut items = vec![];
    let mut view = vec![];
    for (index, row) in rows.iter().enumerate() {
        let mut overlap = conflicts(&list, times(&row.start, &row.end)?);
        for (other, peer) in rows.iter().enumerate() {
            if other != index
                && ubaa_tools::campus::overlaps(
                    (peer.start.as_str(), peer.end.as_str()),
                    (row.start.as_str(), row.end.as_str()),
                )
            {
                overlap.push(super::detail::external(&peer.title));
            }
        }
        if list.stale || !list.missing_sources.is_empty() {
            overlap.push("部分占用资料未核实".into());
        }
        let record = call
            .context
            .draft_item(json!({"start":row.start,"end":row.end}))?;
        let item_ref = record.ref_id.clone();
        records.push(record);
        view.push(json!({"item_ref":item_ref,"title":super::detail::external(&row.title),"start":row.start,"end":row.end,"conflicts":overlap}));
        items.push(DraftItem {
            item_ref,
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
