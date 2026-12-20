use super::{DetailResolver, detail, external, parse, plan, search};
use crate::{
    agent::{
        protocol::{ToolError, ToolProjection, UntrustedContent},
        runtime::{CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler},
    },
    history::PastConversation,
};
use chrono::Utc;
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    fmt::Write,
    num::{NonZeroU32, NonZeroUsize},
};

pub(super) struct Search;
pub(super) struct Conversation;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Args {
    #[serde(default)]
    query: String,
    days: Option<NonZeroU32>,
    limit: Option<NonZeroUsize>,
    #[serde(default)]
    offset: usize,
}

fn score(query: &search::Query, chat: &PastConversation) -> (u8, usize) {
    let mut text = chat.title.clone();
    for (prompt, answer) in &chat.turns {
        let _ = write!(text, "\n{prompt}\n{answer}");
    }
    let (tier, weight) = query.score(&text);
    let (title_tier, title_weight) = query.score(&chat.title);
    (tier, weight + 2 * (usize::from(title_tier) + title_weight))
}

fn project(
    query: &search::Query,
    chat: &PastConversation,
) -> Result<(Value, RefRecord), ToolError> {
    let record = RefRecord::new(
        RefKind::Object("conversation".into()),
        json!(["conversation", chat.id]).to_string(),
        OpaqueLocal::Object(json!({"conversation_id":chat.id})),
    );
    let snippets: Vec<_> = chat
        .turns
        .iter()
        .filter_map(|(prompt, answer)| {
            let text = format!("{prompt}\n{answer}");
            query.snippet(&text).map(UntrustedContent::new)
        })
        .take(2)
        .collect();
    let data = json!({"ref":record.ref_id,"title":external(&chat.title),
        "updated_at":search::beijing(chat.updated_at_ms)?,"turn_count":chat.turn_count,"snippets":snippets});
    Ok((data, record))
}

impl ToolHandler for Search {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "search_conversations".try_into().unwrap(),
            "检索当前会话以外的过往对话，按标题和问答匹配。省略 query 时按最近更新排序，days 限定最近天数，offset 续查。用 get_item_detail 读取全文。",
            json!({"type":"object","additionalProperties":false,"properties":{
                "query":{"type":"string"},"days":{"type":"integer","minimum":1},
                "limit":{"type":"integer","minimum":1,"maximum":10,"default":5},
                "offset":{"type":"integer","minimum":0,"default":0}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let _: Args = parse(&args)?;
        Ok(plan(args, vec![], "检索过往对话"))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args: Args = parse(&call.arguments)?;
            let query = search::Query::new(&args.query);
            let limit = args.limit.map_or(5, NonZeroUsize::get).min(10);
            let since = args
                .days
                .map(|days| Utc::now().timestamp_millis() - i64::from(days.get()) * 86_400_000);
            let binding = call.context.binding()?;
            let mut chats = binding
                .with_memories(|store| {
                    store.history().past_conversations(
                        &binding.session_id,
                        since,
                        !query.is_empty(),
                    )
                })
                .map_err(|_| ToolError::unavailable())?;
            if !query.is_empty() {
                chats = search::ranked(chats, |chat| score(&query, chat));
            }
            search::page(chats, args.offset, limit, |chat| project(&query, &chat))
        })
    }
}

impl DetailResolver for Conversation {
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let OpaqueLocal::Object(local) = &call.records[0].local_payload else {
                return Err(ToolError::stale());
            };
            let id = local["conversation_id"]
                .as_str()
                .ok_or_else(ToolError::stale)?;
            let turns = call
                .context
                .binding()?
                .with_memories(|store| store.history().visible_turns(id))
                .map_err(|_| ToolError::stale())?;
            let body = turns
                .into_iter()
                .map(|(prompt, answer)| format!("用户：{prompt}\n助手：{answer}"))
                .collect::<Vec<_>>()
                .join("\n\n");
            detail::chunk(&body, offset, &[], false)
        })
    }
}
