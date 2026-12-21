mod academic;
mod agenda;
mod app;
mod appeals;
mod ask;
mod campus;
mod cards;
mod conversations;
mod detail;
mod draft;
mod exercise;
mod files;
mod free_slots;
mod grades;
mod loans;
mod memory;
mod projection;
mod recording;
mod schedule;
mod search;
mod spaces;

pub use app::AppCapabilities;
pub(crate) use detail::external;

use super::{
    protocol::{Coverage, CoverageState, ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, ExecutionMode, Invocation, RefKind, ToolFuture, ToolRegistry, TurnContext,
    },
};
use serde::de::DeserializeOwned;
use serde_json::Value;
use std::collections::HashMap;

pub trait DetailResolver: Send + Sync {
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection>;
}

#[derive(Default)]
pub struct DetailRegistry(HashMap<String, Box<dyn DetailResolver>>);

impl DetailRegistry {
    pub fn register(&mut self, tag: &str, resolver: impl DetailResolver + 'static) {
        self.0.insert(tag.into(), Box::new(resolver));
    }
    fn get(&self, kind: &RefKind) -> Option<&dyn DetailResolver> {
        let RefKind::Object(tag) = kind else {
            return None;
        };
        self.0.get(tag).map(Box::as_ref)
    }
}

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
    let mut details = DetailRegistry::default();
    academic::register(registry, academic);
    registry.register(grades::Grades);
    campus::register(registry);
    appeals::register(registry, &mut details);
    if academic != Academic::Graduate {
        exercise::register(registry);
    }
    files::register(registry, &mut details);
    app::register(registry, capabilities);
    details.register("assignment", detail::Body);
    details.register("boya", detail::Body);
    details.register("booking", spaces::Booking);
    registry.register(recording::List);
    registry.register(recording::Read);
    registry.register(loans::Loans);
    registry.register(loans::Renew);
    registry.register(spaces::MyBookings);
    registry.register(spaces::Spaces(campus));
    registry.register(memory::Recall);
    registry.register(memory::Manage);
    registry.register(conversations::Search);
    details.register("conversation", conversations::Conversation);
    registry.register(details);
    let beijing = match campus {
        Campus::Beijing => true,
        Campus::Hangzhou => false,
        Campus::Unknown => return,
    };
    registry.register(spaces::Book);
    registry.register(schedule::Schedule);
    registry.register(free_slots::Slots(beijing));
    registry.register(agenda::Agenda);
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
#[test]
fn page_counts_all_matches_before_slicing() {
    let rows = (0..21).map(|index| (Value::from(index), None)).collect();
    let output = page(rows, None, None, vec![]).unwrap().model_view;
    assert_eq!(output.data.unwrap()["total_count"], 21);
    assert_eq!(output.coverage.unwrap().next_page.unwrap().get(), 2);
}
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
async fn facts<Output: DeserializeOwned>(
    ctx: &TurnContext,
    request: ubaa_tools::backend::ReadQuery,
) -> Result<Output, ToolError> {
    let value = ctx.campus(request).await?;
    serde_json::from_value(value).map_err(|_| ToolError::unavailable())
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
