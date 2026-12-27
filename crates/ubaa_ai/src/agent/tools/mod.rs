mod academic;
mod agenda;
mod app;
mod appeals;
mod ask;
mod campus;
mod cards;
mod conversations;
mod detail;
mod exercise;
mod files;
mod free_slots;
mod grades;
mod loans;
pub(crate) mod mail;
mod memory;
mod projection;
mod recording;
mod schedule;
mod search;
mod spaces;
pub(crate) mod web;

pub use app::AppCapabilities;

use super::{
    protocol::{Coverage, CoverageState, ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{CallPlan, ExecutionMode, ToolRegistry},
};
use serde::de::DeserializeOwned;
use serde_json::Value;
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Academic {
    #[default]
    Unknown,
    Undergraduate,
    Graduate,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Campus {
    Beijing,
    Hangzhou,
    #[default]
    Unknown,
}

#[cfg(test)]
pub fn register_tools(registry: &mut ToolRegistry, campus: Campus) {
    register_with_host(registry, campus, AppCapabilities::default());
}

#[cfg(test)]
pub fn register_with_host(
    registry: &mut ToolRegistry,
    campus: Campus,
    capabilities: AppCapabilities,
) {
    register_scoped(registry, campus, Academic::Unknown, capabilities);
}
pub fn register_scoped(
    registry: &mut ToolRegistry,
    campus: Campus,
    academic: Academic,
    capabilities: AppCapabilities,
) {
    registry.register(ask::AskUser);
    academic::register(registry, academic);
    registry.register(grades::Grades);
    campus::register(registry);
    appeals::register(registry);
    if academic != Academic::Graduate {
        exercise::register(registry);
    }
    files::register(registry);
    app::register(registry, capabilities);
    registry.register(recording::List);
    registry.register(recording::Read);
    registry.register(recording::ExportPpt);
    registry.register(recording::ExportNotes);
    registry.register(loans::Loans);
    registry.register(loans::Renew);
    registry.register(spaces::MyBookings);
    registry.register(spaces::Spaces(campus));
    registry.register(memory::Recall);
    registry.register(memory::Manage);
    registry.register(conversations::Search);
    registry.register(detail::GetItemDetail);
    registry.register(web::FetchUrl);
    registry.register(web::WebSearch);
    let beijing = match campus {
        Campus::Beijing => true,
        Campus::Hangzhou => false,
        Campus::Unknown => return,
    };
    registry.register(spaces::Book);
    registry.register(schedule::Schedule);
    registry.register(free_slots::Slots(beijing));
    registry.register(agenda::Agenda::Manage);
    registry.register(agenda::Agenda::Overlay);
}

fn invalid_arg(message: &'static str) -> ToolError {
    ToolError::new(ErrorCode::InvalidArgs, message)
}
fn invalid_detail(message: String) -> ToolError {
    ToolError {
        code: ErrorCode::InvalidArgs,
        message,
    }
}
fn invalid() -> ToolError {
    ToolError::new(ErrorCode::InvalidArgs, "请按工具定义检查参数和时间范围")
}

type Listed = (Value, Option<super::runtime::RefRecord>);
fn page(
    rows: Vec<Listed>,
    number: Option<std::num::NonZeroU32>,
    limit: Option<std::num::NonZeroU32>,
    missing: Vec<String>,
) -> Result<ToolProjection, ToolError> {
    let number = number.map_or(1, std::num::NonZeroU32::get);
    let limit = limit.map_or(20, std::num::NonZeroU32::get);
    let offset = ((number - 1) as usize).saturating_mul(limit as usize);
    let total = rows.len();
    let more = total > offset.saturating_add(limit as usize);
    let mut items = vec![];
    let mut refs = vec![];
    for (item, record) in rows.into_iter().skip(offset).take(limit as usize) {
        items.push(item);
        refs.extend(record);
    }
    let mut output = super::protocol::ToolOutput::ok(
        serde_json::json!({"items":items,"page":number,"limit":limit,"total_count":total}),
    );
    let mut info = coverage(items.is_empty(), missing, false, more);
    if more {
        info.next_page = number.checked_add(1).and_then(std::num::NonZeroU32::new);
    }
    output.coverage = Some(info);
    let mut projection = ToolProjection::new(output)?;
    projection.local_refs = refs;
    Ok(projection)
}

fn parse<Input: DeserializeOwned>(value: &Value) -> Result<Input, ToolError> {
    serde_json::from_value(value.clone()).map_err(|_| {
        if ["page", "limit"].into_iter().any(|key| {
            value.get(key).is_some_and(|entry| {
                entry
                    .as_u64()
                    .is_none_or(|number| number == 0 || number > u64::from(u32::MAX))
            })
        }) {
            invalid_arg("page 和 limit 必须是从 1 开始的正整数")
        } else {
            invalid()
        }
    })
}
fn plan(arguments: Value, refs: Vec<RefId>, title: &'static str) -> CallPlan {
    CallPlan {
        mode: ExecutionMode::ReadOnly,
        arguments,
        refs,
        title,
        summary: None,
    }
}
fn coverage(empty: bool, missing_sources: Vec<String>, stale: bool, more: bool) -> Coverage {
    let completeness = if !missing_sources.is_empty() || more {
        CoverageState::Partial
    } else if empty {
        CoverageState::Empty
    } else {
        CoverageState::Complete
    };
    Coverage {
        state: completeness,
        missing_sources,
        stale,
        truncated: more,
        has_more: more,
        next_page: None,
    }
}
