use super::{DetailRegistry, DetailResolver, coverage, facts, invalid, parse, plan, schedule};
use crate::agent::{
    protocol::{
        ErrorCode, RefId, ToolError, ToolOutput, ToolProjection, UiCard, UntrustedContent, safe,
    },
    runtime::{
        CallPlan, DataCategory, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture,
        ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Query {
    target_ref: RefId,
    #[serde(default)]
    offset: usize,
}

fn unsupported() -> ToolError {
    ToolError::new(ErrorCode::Unsupported, "该对象暂不支持读取详情")
}

impl ToolHandler for DetailRegistry {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "get_item_detail".try_into().unwrap(),
            "读取预约详情、SPOC 作业要求和附件名、课程资料或文件正文，长正文按 next_offset 续读。",
            json!({"type":"object","additionalProperties":false,"required":["target_ref"],"properties":{"target_ref":{"type":"string"},"offset":{"type":"integer","minimum":0}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Query = parse(&args)?;
        Ok(plan(args, vec![query.target_ref], vec![]))
    }
    fn additional_categories(&self, _plan: &CallPlan, kind: &RefKind) -> Vec<DataCategory> {
        self.get(kind)
            .map(DetailResolver::category)
            .into_iter()
            .collect()
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        if record.kind == RefKind::Object("booking".into()) {
            return super::spaces::refresh(ctx, record);
        }
        if super::catalog::is_entry(record) {
            return super::catalog::refresh(ctx, record);
        }
        schedule::revalidate(ctx, record)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: Query = parse(&call.arguments)?;
            self.get(&call.records[0].kind)
                .ok_or_else(unsupported)?
                .resolve(call, query.offset)
                .await
        })
    }
}

pub(super) struct Spoc;
#[derive(Deserialize)]
struct Detail {
    body: String,
    attachments: Vec<String>,
    stale: bool,
}

pub(super) fn external(text: &str) -> String {
    if crate::privacy::check(text).is_err() || text.contains("提取码") {
        return "[已隐藏]".into();
    }
    text.split_inclusive(char::is_whitespace)
        .map(|word| {
            if word.trim() == "/" {
                word
            } else if word.contains(['/', '\\']) || !safe(&json!(word)) {
                "[已隐藏] "
            } else {
                word
            }
        })
        .collect()
}

impl DetailResolver for Spoc {
    fn category(&self) -> DataCategory {
        DataCategory::Detail("assignment_body".into())
    }
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let OpaqueLocal::Object(local) = &call.records[0].local_payload else {
                return Err(unsupported());
            };
            let request = if super::catalog::is_entry(&call.records[0]) && local["folder"] == false
            {
                json!({"domain":"catalog","scope":local["scope"],"target":local["target"],"detail":true})
            } else if local["source"] == "spoc" {
                json!({
                    "kind":"assignment_detail",
                    "assignment_id":local["assignment_id"],
                    "course_id":local["course_id"]
                })
            } else {
                return Err(unsupported());
            };
            let detail: Detail = facts(call.context, request).await?;
            let text = external(&detail.body);
            let mut chars = text.chars().skip(offset);
            let chunk: String = chars.by_ref().take(2048).collect();
            if offset > 0 && chunk.is_empty() {
                return Err(invalid());
            }
            let more = chars.next().is_some();
            let names: Vec<_> = detail
                .attachments
                .iter()
                .map(|name| external(name))
                .collect();
            let mut data = json!({
                "body":UntrustedContent::new(&chunk),
                "attachments":names.iter().map(UntrustedContent::new).collect::<Vec<_>>()
            });
            if more {
                data["next_offset"] = json!(offset + 2048);
            }
            let mut output = ToolOutput::ok(data);
            output.coverage = Some(coverage(
                chunk.is_empty() && names.is_empty(),
                vec![],
                detail.stale,
                more,
            ));
            let mut projection = ToolProjection::new(output)?;
            let file = local["domain"] == "catalog" && local["view"] != "assignments";
            projection.ui_cards.push(UiCard::Info {
                title: if file { "文件详情" } else { "作业详情" }.into(),
                rows: vec![
                    (if file { "正文" } else { "要求" }.into(), chunk),
                    ("附件".into(), names.join("、")),
                ],
            });
            Ok(projection)
        })
    }
}
