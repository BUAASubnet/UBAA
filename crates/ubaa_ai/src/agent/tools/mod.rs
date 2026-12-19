mod academic;
mod agenda;
mod app;
mod campus;
mod detail;
mod draft;
mod exercise;
mod files;
mod free_slots;
mod loans;
mod memory;
mod projection;
mod schedule;
mod spaces;

pub use app::AppCapabilities;
pub use loans::LoanEntry;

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

#[derive(Clone, Copy)]
pub enum Campus {
    Beijing,
    Hangzhou,
    Unknown,
}

pub fn register_tools(registry: &mut ToolRegistry, campus: Campus) {
    register_with_host(registry, campus, AppCapabilities::default());
}

pub fn register_with_host(
    registry: &mut ToolRegistry,
    campus: Campus,
    capabilities: AppCapabilities,
) {
    let mut details = DetailRegistry::default();
    academic::register(registry);
    campus::register(registry);
    exercise::register(registry);
    files::register(registry, &mut details);
    app::register(registry, capabilities);
    details.register("assignment", detail::Spoc);
    details.register("booking", spaces::Booking);
    registry.register(loans::Loans);
    registry.register(loans::Renew);
    registry.register(spaces::Spaces);
    if capabilities.memory_enabled {
        registry.register(memory::Recall);
        registry.register(memory::Manage);
    }
    registry.register(details);
    let beijing = match campus {
        Campus::Beijing => true,
        Campus::Hangzhou => false,
        Campus::Unknown => return,
    };
    registry.register(spaces::Book(beijing));
    registry.register(schedule::Schedule(beijing));
    registry.register(free_slots::Slots(beijing));
    registry.register(agenda::Agenda(beijing));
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
    let more = rows.len() > offset.saturating_add(limit as usize);
    let mut items = vec![];
    let mut refs = vec![];
    for (item, record) in rows.into_iter().skip(offset).take(limit as usize) {
        items.push(item);
        refs.extend(record);
    }
    let mut output = super::protocol::ToolOutput::ok(
        serde_json::json!({"items":items,"page":number,"limit":limit}),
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

async fn prepare_target(
    ctx: &TurnContext,
    request: Value,
    field: &str,
    key: &str,
    effect: String,
) -> Result<super::runtime::PreparedAction, ToolError> {
    let actions = ctx.host_prepare(request.clone(), None).await?;
    let [mut action]: [_; 1] = actions.try_into().map_err(|_| ToolError::unavailable())?;
    if action.local[field] != request[field]
        || action.local["kind"] != request["kind"]
        || request[field]["route"] != action.route
        || action
            .resource
            .as_ref()
            .is_none_or(|token| token.0.is_empty())
    {
        return Err(ToolError::stale());
    }
    action.canonical_object_key = key.into();
    action.effect_key = effect;
    Ok(action)
}
fn parse<Input: DeserializeOwned>(value: &Value) -> Result<Input, ToolError> {
    serde_json::from_value(value.clone()).map_err(|_| invalid())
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
    request: Value,
) -> Result<Output, ToolError> {
    let value = ctx
        .host_read(request)
        .await?
        .facts
        .ok_or_else(ToolError::unavailable)?;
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
