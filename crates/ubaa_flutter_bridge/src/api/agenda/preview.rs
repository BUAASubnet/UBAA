use super::convert::{error, id, invalid, time};
use super::models::{
    BridgeAgendaContent, BridgeAgendaDraft, BridgeAgendaEditScope, BridgeAgendaError,
    BridgeAgendaItem, BridgeAgendaTime,
};
use ubaa_core::facade as core;

pub struct BridgeAgendaPreview {
    pub occurrences: Vec<BridgeAgendaContent>,
    pub incomplete: bool,
    pub rule: String,
}

fn original(row: BridgeAgendaItem) -> Result<core::AgendaItem, BridgeAgendaError> {
    Ok(core::AgendaItem {
        id: id(&row.id)?,
        content: row.content.try_into()?,
        rrule: row.rrule,
        exdates: row
            .exdates
            .into_iter()
            .map(TryInto::try_into)
            .collect::<Result<_, _>>()?,
        overrides: row
            .overrides
            .into_iter()
            .map(|entry| Ok((entry.recurrence_id, entry.content.try_into()?)))
            .collect::<Result<_, BridgeAgendaError>>()?,
        completions: row
            .completions
            .into_iter()
            .map(|entry| Ok((entry.recurrence_id, time(entry.completed_at)?)))
            .collect::<Result<_, BridgeAgendaError>>()?,
        created_at: row.created_at.try_into()?,
        updated_at: row.updated_at.try_into()?,
        deleted_at: time(row.deleted_at)?,
        locally_modified: row.locally_modified,
    })
}

/// 按正式编辑语义预览半年内的实际发生项。
/// # Errors
/// 系列、发生时间或日期范围无效时返回日程错误。
pub async fn preview_agent_series(
    previous: Option<BridgeAgendaItem>,
    draft: BridgeAgendaDraft,
    scope: BridgeAgendaEditScope,
    at: Option<BridgeAgendaTime>,
) -> Result<BridgeAgendaPreview, BridgeAgendaError> {
    super::task(move || {
        let content: core::AgendaContent = draft.content.try_into()?;
        let anchor = content.anchor().ok_or_else(invalid)?;
        let item = if let Some(row) = previous {
            original(row)?
                .preview_edit(scope.into(), time(at)?, content, draft.rrule)
                .map_err(error)?
        } else {
            let mut item = core::AgendaItem::new(content, anchor);
            item.rrule = draft.rrule;
            item.exdates = draft
                .exdates
                .into_iter()
                .map(TryInto::try_into)
                .collect::<Result<_, _>>()?;
            item
        };
        let to = anchor
            .datetime
            .date_naive()
            .checked_add_days(chrono::Days::new(183))
            .ok_or_else(invalid)?;
        let (rows, incomplete) = item.preview_series(to).map_err(error)?;
        Ok(BridgeAgendaPreview {
            occurrences: rows.into_iter().map(|row| row.content.into()).collect(),
            incomplete,
            rule: item.rrule.ok_or_else(invalid)?,
        })
    })
    .await
}
