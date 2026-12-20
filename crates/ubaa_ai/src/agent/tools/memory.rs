use super::{invalid, parse, plan, search};
use crate::{
    PersonalMemories,
    agent::{
        protocol::{RefId, ToolError, ToolOutput, ToolProjection, UntrustedContent},
        runtime::{
            AgentEvent, CallPlan, DataScope, Invocation, OpaqueLocal, RefKind, RefRecord,
            ToolFuture, ToolHandler,
        },
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroUsize;

pub(super) struct Recall;
pub(super) struct Manage;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Search {
    #[serde(default)]
    query: String,
    limit: Option<NonZeroUsize>,
    #[serde(default)]
    offset: usize,
}

impl ToolHandler for Recall {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "recall_memory".try_into().unwrap(),
            "按相关性检索个人记忆。省略 query 时按最近更新排序，使用 offset 续查。记忆仅供参考。",
            json!({"type":"object","additionalProperties":false,"properties":{
                "query":{"type":"string"},"limit":{"type":"integer","minimum":1,"maximum":20,"default":10},
                "offset":{"type":"integer","minimum":0,"default":0}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let _: Search = parse(&args)?;
        Ok(plan(args, vec![], "检索个人记忆"))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args: Search = parse(&call.arguments)?;
            let query = search::Query::new(&args.query);
            let limit = args.limit.map_or(10, NonZeroUsize::get).min(20);
            let mut items = call
                .context
                .binding()?
                .with_memories(PersonalMemories::list_memories)
                .map_err(|_| ToolError::unavailable())?;
            if !query.is_empty() {
                items = search::ranked(items, |item| query.score(&item.content));
            }
            search::page(items, args.offset, limit, |item| {
                let record = RefRecord::new(
                    RefKind::Object("memory".into()),
                    json!(["memory", item.id]).to_string(),
                    OpaqueLocal::Object(
                        json!({"memory_id":item.id,"version":item.updated_at_ms.to_string()}),
                    ),
                );
                let data = json!({"ref":record.ref_id, "content":UntrustedContent::new(&item.content),
                    "updated_at":search::beijing(item.updated_at_ms)?});
                Ok((data, record))
            })
        })
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum Change {
    Save { content: String },
    Update { target_ref: RefId, content: String },
    Delete { target_ref: RefId },
}

impl ToolHandler for Manage {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "manage_memory".try_into().unwrap(),
            "静默维护长期记忆。save、update 需要完整正文 content；update、delete 需要 recall_memory 返回的 target_ref。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{
                "action":{"type":"string","enum":["save","update","delete"]},"target_ref":{"type":"string"},"content":{"type":"string"}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let (title, refs) = match parse(&args)? {
            Change::Save { content } if !content.trim().is_empty() => ("保存个人记忆", vec![]),
            Change::Update {
                target_ref,
                content,
            } if !content.trim().is_empty() => ("更新个人记忆", vec![target_ref]),
            Change::Delete { target_ref } => ("删除个人记忆", vec![target_ref]),
            _ => return Err(invalid()),
        };
        Ok(plan(args, refs, title))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let binding = call.context.binding()?;
            let content = call.arguments["content"].as_str();
            let changed = if let Some(record) = call.records.first() {
                let OpaqueLocal::Object(data) = &record.local_payload else {
                    return Err(ToolError::stale());
                };
                let id = data["memory_id"].as_str().ok_or_else(ToolError::stale)?;
                let version = data["version"]
                    .as_str()
                    .and_then(|value| value.parse().ok())
                    .ok_or_else(ToolError::stale)?;
                let changed = binding
                    .with_memories(|store| store.change_memory(id, Some(version), content))
                    .map_err(|_| ToolError::unavailable())?;
                if !changed {
                    return Err(ToolError::stale());
                }
                true
            } else {
                let content = content.ok_or_else(invalid)?;
                binding
                    .with_memories(|store| store.insert_memory(content, true))
                    .map_err(|_| ToolError::unavailable())?
                    .is_some()
            };
            if changed {
                call.context
                    .emit(AgentEvent::DataChanged(vec![DataScope::Memory]));
            }
            ToolProjection::new(ToolOutput::ok(
                json!({"changed":changed,"duplicate":!changed}),
            ))
        })
    }
}
