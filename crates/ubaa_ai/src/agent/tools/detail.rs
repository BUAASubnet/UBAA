use super::{DetailRegistry, DetailResolver, coverage, facts, invalid, parse, plan};
use crate::agent::{
    protocol::{ErrorCode, RefId, ToolError, ToolOutput, ToolProjection, UntrustedContent, safe},
    runtime::{CallPlan, Invocation, OpaqueLocal, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use ubaa_tools::backend::ReadQuery;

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
            "读取 iHome 诉求与部门回复、平台公告、预约详情、SPOC、Judge 作业要求和题目、博雅课程完整详情、课程资料或文件正文，长正文按 next_offset 续读。",
            json!({"type":"object","additionalProperties":false,"required":["target_ref"],"properties":{"target_ref":{"type":"string"},"offset":{"type":"integer","minimum":0}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: Query = parse(&args)?;
        Ok(plan(args, vec![query.target_ref], "读取详情"))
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

pub(super) struct Body;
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
            if word.contains("://")
                || [
                    "~/", "../", "./", "/opt/", "/var/", "/etc/", "mailto:", "data:", "tel:",
                ]
                .iter()
                .any(|prefix| word.starts_with(prefix))
                || !safe(&json!(word))
            {
                "[已隐藏] "
            } else {
                word
            }
        })
        .collect()
}

impl DetailResolver for Body {
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let OpaqueLocal::Object(local) = &call.records[0].local_payload else {
                return Err(unsupported());
            };
            let request = if local["domain"] == "files" && local["folder"] == false {
                ReadQuery::FileDetail(parse(&local["target"])?)
            } else if local["domain"] == "academic"
                && matches!(
                    local["scope"].as_str(),
                    Some("boya_available" | "boya_enrolled")
                )
            {
                ReadQuery::BoyaDetail(
                    local["target"]["course_id"]
                        .as_str()
                        .and_then(|id| id.parse().ok())
                        .ok_or_else(ToolError::stale)?,
                )
            } else if local["source"] == "judge" {
                ReadQuery::JudgeDetail {
                    assignment_id: parse(&local["assignment_id"])?,
                    course_id: parse(&local["course_id"])?,
                }
            } else if local["source"] == "spoc" {
                ReadQuery::AssignmentDetail {
                    assignment_id: parse(&local["assignment_id"])?,
                    course_id: parse(&local["course_id"])?,
                }
            } else {
                return Err(unsupported());
            };
            let detail: Detail = facts(call.context, request).await?;
            let text = detail
                .body
                .split('\n')
                .map(external)
                .collect::<Vec<_>>()
                .join("\n");
            let mut chars = text.chars().skip(offset);
            let chunk: String = chars.by_ref().take(2048).collect();
            if offset > 0 && chunk.is_empty() {
                return Err(invalid());
            }
            let more = chars.next().is_some();
            let names: Vec<_> = detail
                .attachments
                .iter()
                .map(|name| UntrustedContent::new(external(name)))
                .collect();
            let mut data = json!({
                "body":UntrustedContent::new(&chunk),
                "attachments":names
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
            ToolProjection::new(output)
        })
    }
}

#[test]
fn external_keeps_campus_text_and_hides_private_material() {
    let text = "2026/05/01 3/4 A/B测试 学院路/沙河";
    assert_eq!(external(text), text);
    for value in [
        "/private/var/example",
        "/tmp/private",
        "file:///private",
        "mailto:demo@example.invalid",
        "~/Documents/private",
        "https://example.invalid/private",
        "提取码：abcd",
        "password=private",
    ] {
        assert!(external(value).contains("[已隐藏]"), "{value}");
    }
}
