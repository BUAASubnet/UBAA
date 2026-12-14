use super::{DetailRegistry, DetailResolver, detail::Spoc};
use super::{ToolRegistry, facts, invalid, parse, plan, projection};
use crate::agent::{
    protocol::{RefId, ToolError, ToolProjection},
    runtime::{
        CallPlan, CheckClue, CheckOutcome, DataCategory, ExecutionMode, Invocation, OpaqueLocal,
        PreparedAction, RefRecord, ToolFuture, ToolHandler, TurnContext,
    },
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
pub(super) fn register(registry: &mut ToolRegistry, details: &mut DetailRegistry) {
    registry.register(Read);
    registry.register(Write);
    details.register("course_material", Body);
    details.register("file", Body);
}
struct Body;
impl DetailResolver for Body {
    fn category(&self) -> DataCategory {
        DataCategory::Sensitive("file_body".into())
    }
    fn resolve<'call>(
        &'call self,
        call: &'call Invocation<'_>,
        offset: usize,
    ) -> ToolFuture<'call, ToolProjection> {
        Spoc.resolve(call, offset)
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilesFilter {
    scope: String,
    view: Option<String>,
    target_ref: Option<RefId>,
    #[serde(rename = "query")]
    _query: Option<String>,
    #[serde(rename = "page")]
    _page: Option<NonZeroU32>,
    #[serde(rename = "limit")]
    _limit: Option<NonZeroU32>,
}
const SCOPES: &[&str] = &["bhpan", "cloud_print", "spoc_files"];
struct Read;
impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "list_files".try_into().unwrap(),
            "云盘 view 为 directory、shares、trash；云打印 documents、scans；SPOC courses、assignments、classroom。用 target_ref 进入目录。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"view":{"type":"string","enum":["directory","shares","trash","documents","scans","courses","assignments","classroom"]},"target_ref":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: FilesFilter = parse(&args)?;
        let scope = query.scope.as_str();
        if !SCOPES.contains(&scope)
            || !matches!(
                (scope, query.view.as_deref()),
                (_, None)
                    | ("bhpan", Some("directory" | "shares" | "trash"))
                    | ("cloud_print", Some("documents" | "scans"))
                    | ("spoc_files", Some("courses" | "assignments" | "classroom"))
            )
            || query.target_ref.is_some() && scope == "cloud_print"
        {
            return Err(invalid());
        }
        let categories = vec![DataCategory::Daily(scope.into())];
        Ok(plan(
            args,
            query.target_ref.into_iter().collect(),
            categories,
        ))
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        projection::refresh(ctx, record)
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope = args["scope"].as_str().ok_or_else(invalid)?;
            let parent = call.records.first().map(projection::local).transpose()?;
            if parent.is_some_and(|item| {
                item["scope"] != scope
                    || item["folder"] != true
                    || !args["view"].is_null() && item["view"] != args["view"]
            }) {
                return Err(invalid());
            }
            let data: Value = facts(
                call.context,
                json!({
                    "domain":"files", "scope":scope,
                    "view":args["view"],
                    "target":parent.map(|value| &value["target"])
                }),
            )
            .await?;
            let (key, title, fields) = match scope {
                "bhpan" | "cloud_print" | "spoc_files" => (
                    "items",
                    "文件",
                    [
                        ("name", "名称"),
                        ("folder", "文件夹"),
                        ("size", "大小"),
                        ("updated_at", "更新时间"),
                        ("kind", "类型"),
                        ("view", "视图"),
                    ]
                    .as_slice(),
                ),
                _ => return Err(invalid()),
            };
            let value = &data[key];
            let entries = match value {
                Value::Array(rows) => rows.as_slice(),
                Value::Object(_) => std::slice::from_ref(value),
                _ => return Err(ToolError::unavailable()),
            };
            let result = projection::project(call, &data, entries, fields, title)?;
            Ok(result)
        })
    }
}
fn accepts(action: &str, target: &Value) -> bool {
    let scope = target["scope"].as_str().unwrap_or_default();
    match action {
        "submit_assignment" | "download_submission" => {
            scope == "spoc_files" && target["view"] == "assignments"
        }
        "export_ppt" => scope == "spoc_files" && target["view"] == "classroom",
        "print_cancel" | "delete_scan" => scope == "cloud_print",
        "preview" | "open" => matches!(scope, "bhpan" | "cloud_print"),
        "download" => matches!(
            scope,
            "bhpan" | "cloud_print" | "spoc_files" | "course_materials"
        ),
        "delete_forever" | "restore" => scope == "bhpan" && target["view"] == "trash",
        "update_share" | "cancel_share" | "copy_link" => {
            scope == "bhpan" && target["view"] == "shares"
        }
        "upload" | "create_folder" => scope == "bhpan" && target["folder"] == true,
        _ => scope == "bhpan" && matches!(target["view"].as_str(), None | Some("directory")),
    }
}
fn warning(action: &str) -> &'static str {
    match action {
        "submit_assignment" => "高风险：将向课程提交最终作业，可能覆盖原提交。",
        "delete_forever" | "delete_scan" => "高风险：永久删除后无法恢复。",
        "create_share" | "update_share" => "高风险：持有分享凭据的人可访问文件。",
        "cancel_share" => "高风险：取消后原分享链接失效。",
        _ => "",
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilesCommand {
    action: String,
    target_ref: Option<RefId>,
    destination_ref: Option<RefId>,
    name: Option<String>,
}
const ACTIONS: &[&str] = &[
    "download",
    "download_submission",
    "upload",
    "submit_assignment",
    "preview",
    "open",
    "create_folder",
    "rename",
    "move",
    "copy",
    "recycle",
    "restore",
    "delete_forever",
    "create_share",
    "update_share",
    "cancel_share",
    "copy_link",
    "save_received",
    "download_received",
    "print_submit",
    "print_cancel",
    "export_ppt",
    "delete_scan",
];
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "manage_files".try_into().unwrap(),
            "按文件引用办理。移动复制须给 destination_ref；create_folder 用 name，省略 target_ref 时在个人云盘根目录新建，指定子目录须传文件夹引用；改名用 name；上传由本人选择文件。不得提供路径或提取码。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{"action":{"type":"string","enum":ACTIONS},"target_ref":{"type":"string"},"destination_ref":{"type":"string"},"name":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: FilesCommand = parse(&args)?;
        let action = input.action.as_str();
        if !ACTIONS.contains(&action)
            || !matches!(action, "upload" | "create_folder")
                && input.target_ref.is_some()
                    == matches!(
                        action,
                        "print_submit" | "save_received" | "download_received"
                    )
            || input.destination_ref.is_some() != matches!(action, "copy" | "move")
            || input.name.is_some() != matches!(action, "create_folder" | "rename")
            || input.name.as_ref().is_some_and(|text| {
                text.trim().is_empty()
                    || text.contains(['/', '\\'])
                    || !crate::agent::protocol::safe(&json!(text))
            })
        {
            return Err(invalid());
        }
        let categories = match action {
            "print_submit" => vec![DataCategory::Daily("cloud_print".into())],
            "upload" | "create_folder" | "save_received" | "download_received" => {
                vec![DataCategory::Daily("bhpan".into())]
            }
            _ => vec![],
        };
        let mut result = plan(
            args,
            input
                .target_ref
                .into_iter()
                .chain(input.destination_ref)
                .collect(),
            categories,
        );
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn revalidate<'call>(
        &'call self,
        ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        projection::refresh(ctx, record)
    }
    fn check<'call>(
        &'call self,
        ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        let mut clue = clue;
        if let Some(receipt) = &clue.pending_receipt {
            clue.local["moved"] = receipt.local["moved"].clone();
        }
        projection::check(ctx, clue)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let input: FilesCommand = parse(&call.arguments)?;
            let target = call
                .records
                .first()
                .map(projection::local)
                .transpose()?
                .unwrap_or(&Value::Null);
            let destination = call.records.get(1).map(projection::local).transpose()?;
            if destination.is_some_and(|folder| {
                folder["scope"] != "bhpan" || folder["folder"] != true || folder["view"] == "trash"
            }) || !target.is_null() && !accepts(&input.action, target)
            {
                return Err(invalid());
            }
            let scope = if target["scope"] == "course_materials" {
                json!("spoc_files")
            } else {
                target["scope"].clone()
            };
            let request = json!({"domain":"files","scope":scope,"action":input.action,"target":target["target"],"destination":destination.map(|item|&item["target"]),"name":input.name});
            Ok(vec![
                projection::prepare(call, request, warning(&input.action)).await?,
            ])
        })
    }
}
