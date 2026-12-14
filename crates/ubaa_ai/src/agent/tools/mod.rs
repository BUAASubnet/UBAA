mod agenda;
mod detail;
mod draft;
mod free_slots;
mod memory;
mod schedule;

use super::{
    protocol::{Coverage, CoverageState, ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, DataCategory, ExecutionMode, Invocation, RefKind, ToolFuture, ToolRegistry,
        TurnContext,
    },
};
use serde::de::DeserializeOwned;
use serde_json::Value;
use std::collections::HashMap;

pub trait DetailResolver: Send + Sync {
    fn category(&self) -> DataCategory;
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

pub fn register_tools(registry: &mut ToolRegistry, beijing: bool) {
    let mut details = DetailRegistry::default();
    details.register("assignment", detail::Spoc);
    registry.register(schedule::Schedule(beijing));
    registry.register(free_slots::Slots(beijing));
    registry.register(memory::Recall);
    registry.register(memory::Manage);
    registry.register(details);
    registry.register(agenda::Agenda(beijing));
}

fn invalid() -> ToolError {
    ToolError::new(ErrorCode::InvalidArgs, "请按工具定义检查参数和时间范围")
}
fn parse<Input: DeserializeOwned>(value: &Value) -> Result<Input, ToolError> {
    serde_json::from_value(value.clone()).map_err(|_| invalid())
}
fn plan(arguments: Value, refs: Vec<RefId>, required_categories: Vec<DataCategory>) -> CallPlan {
    CallPlan {
        mode: ExecutionMode::ReadOnly,
        arguments,
        refs,
        required_categories,
        check_operation: None,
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
