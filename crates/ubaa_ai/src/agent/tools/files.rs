use super::{ToolRegistry, invalid, parse, plan, projection};
use crate::agent::runtime::{LocalObject, OpaqueLocal, RefKind, RefRecord};
use crate::agent::{
    protocol::{ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{FileChange, FileEntry, FilesRequest, FilesScope, FilesView};
pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(Read);
    registry.register(Write);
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
            "查询云盘文件与课程课件、资料（scope=spoc_files）。云盘 view 为 directory、shares、trash；view=shares 返回已有分享，含目标类型（folder、kind 为 folder_share/file_share）、分享链接（share_link）与提取码（extract_code，如有），也可传文件或文件夹的 target_ref 查询该项的分享记录；云打印 documents、scans；SPOC courses、assignments。录播请用 list_recordings。用 target_ref 进入目录。",
            json!({"type":"object","additionalProperties":false,"required":["scope"],"properties":{"scope":{"type":"string","enum":SCOPES},"query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1},"view":{"type":"string","enum":["directory","shares","trash","documents","scans","courses","assignments"]},"target_ref":{"type":"string"}}}),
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
                    | ("spoc_files", Some("courses" | "assignments"))
            )
            || query.target_ref.is_some() && scope == "cloud_print"
        {
            return Err(super::invalid_arg(
                "view 按 scope 选择：bhpan 用 directory、shares 或 trash，cloud_print 用 documents 或 scans 且不传 target_ref，spoc_files 用 courses 或 assignments",
            ));
        }
        let title = match scope {
            "bhpan" => "查询云盘文件",
            "cloud_print" => "查询云打印资料",
            "spoc_files" => "查询课程文件",
            _ => return Err(invalid()),
        };
        Ok(plan(args, query.target_ref.into_iter().collect(), title))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let args = &call.arguments;
            let scope: FilesScope = parse(&args["scope"])?;
            let view: Option<FilesView> = parse(&args["view"])?;
            let parent = call.records.first().map(file).transpose()?;
            let share_records_target = scope == FilesScope::Bhpan
                && view == Some(FilesView::Shares)
                && parent.is_some_and(|(domain, entry)| {
                    domain == FilesScope::Bhpan && entry.view == FilesView::Directory
                });
            if !share_records_target
                && parent.is_some_and(|(domain, entry)| {
                    domain != scope || !entry.folder || view.is_some_and(|view| view != entry.view)
                })
            {
                return Err(invalid());
            }
            let data = call
                .context
                .read_files(FilesRequest {
                    scope,
                    view,
                    target: parent.map(|(_, entry)| entry.clone()),
                })
                .await?;
            let fields = &[
                "name",
                "folder",
                "size",
                "updated_at",
                "kind",
                "view",
                "share_link",
                "extract_code",
            ];
            let entries = data.items.into_iter().map(|entry| {
                let key = json!([entry.view, entry.parent, entry.id]).to_string();
                let model = json!(entry);
                let record = RefRecord::new(
                    RefKind::Object("file".into()),
                    key,
                    OpaqueLocal::Object(LocalObject::File {
                        scope,
                        entry: Box::new(entry),
                    }),
                );
                (model, Some(record))
            });
            projection::project(call, data.partial, data.stale, entries, fields)
        })
    }
}
fn file(record: &RefRecord) -> Result<(FilesScope, &FileEntry), ToolError> {
    let OpaqueLocal::Object(LocalObject::File { scope, entry }) = &record.local_payload else {
        return Err(ToolError::stale());
    };
    Ok((*scope, entry))
}
fn accepts(action: &str, (scope, target): (FilesScope, &FileEntry)) -> bool {
    match action {
        "print_cancel" | "delete_scan" => scope == FilesScope::CloudPrint,
        "delete_forever" | "restore" => {
            scope == FilesScope::Bhpan && target.view == FilesView::Trash
        }
        "update_share" | "cancel_share" => {
            scope == FilesScope::Bhpan && target.view == FilesView::Shares
        }
        "create_folder" => scope == FilesScope::Bhpan && target.folder,
        _ => scope == FilesScope::Bhpan && target.view == FilesView::Directory,
    }
}
fn warning(action: &str) -> &'static str {
    match action {
        "delete_forever" | "delete_scan" => "高风险：永久删除后无法恢复。",
        "cancel_share" => "高风险：取消后原分享链接失效。",
        _ => "",
    }
}
#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
struct ShareOptions {
    title: Option<String>,
    expires_at: Option<String>,
    limited_times: Option<i64>,
    permissions: Option<Vec<ubaa_core::facade::BhpanPermission>>,
}
impl ShareOptions {
    fn complete(&self) -> bool {
        self.title.is_some()
            && self.expires_at.is_some()
            && self.limited_times.is_some()
            && self.permissions.is_some()
    }
    fn settings(self, name: Option<&str>, update: bool) -> ubaa_core::facade::BhpanShareSettings {
        use ubaa_core::facade::{BhpanPermission, BhpanShareSettings, SecretValue};
        BhpanShareSettings {
            title: self.title.unwrap_or_else(|| {
                name.filter(|value| !value.trim().is_empty())
                    .unwrap_or("文件分享")
                    .into()
            }),
            expires_at: self.expires_at.unwrap_or_else(|| {
                (chrono::Utc::now() + chrono::Duration::days(7))
                    .with_timezone(&chrono_tz::Asia::Shanghai)
                    .to_rfc3339_opts(chrono::SecondsFormat::Secs, false)
            }),
            limited_times: self
                .limited_times
                .unwrap_or(BhpanShareSettings::UNLIMITED_TIMES),
            permissions: self.permissions.unwrap_or_else(|| {
                vec![
                    BhpanPermission::Display,
                    BhpanPermission::Preview,
                    BhpanPermission::Download,
                ]
            }),
            password: SecretValue::new(""),
            keep_password: update,
        }
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilesCommand {
    share: Option<ShareOptions>,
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
            "按文件引用办理。移动复制须给 destination_ref；create_folder 用 name，省略 target_ref 时在个人云盘根目录新建，指定子目录须传文件夹引用；改名用 name；create_share 可省略 share 或部分字段，默认以文件名创建 7 天有效、不限次数、可预览和下载、无需提取码的公开链接，成功后回执返回 share_link；update_share 须提供完整 share，保留原提取码并在回执返回 share_link 与 extract_code（如有）。查看已有分享链接与提取码请调用 list_files(scope=bhpan, view=shares)。上传、下载、打印提交和作业提交请引导用户前往对应业务页；不接受本地路径参数。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{"action":{"type":"string","enum":ACTIONS},"share":{"type":"object","additionalProperties":false,"properties":{"title":{"type":"string"},"expires_at":{"type":"string","format":"date-time"},"limited_times":{"type":"integer","description":"正整数或 -1（不限）"},"permissions":{"type":"array","items":{"enum":["display","preview","download","create","modify"]}}}},"target_ref":{"type":"string"},"destination_ref":{"type":"string"},"name":{"type":"string"}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: FilesCommand = parse(&args)?;
        let action = input.action.as_str();
        if !ACTIONS.contains(&action)
            || input.share.is_some() && !matches!(action, "create_share" | "update_share")
            || action == "update_share" && !input.share.as_ref().is_some_and(ShareOptions::complete)
            || !matches!(action, "upload" | "create_folder")
                && input.target_ref.is_some()
                    == matches!(
                        action,
                        "print_submit" | "save_received" | "download_received"
                    )
            || input.destination_ref.is_some() != matches!(action, "copy" | "move")
            || input.name.is_some() != matches!(action, "create_folder" | "rename")
            || input
                .name
                .as_ref()
                .is_some_and(|text| text.trim().is_empty() || text.contains(['/', '\\']))
        {
            return Err(invalid());
        }
        let page = match action {
            "submit_assignment" | "download_submission" => {
                Some("请前往 SPOC 作业页选择文件、下载或提交作业。")
            }
            "print_submit" => Some("请前往图书馆云打印页选择文件并提交打印。"),
            "export_ppt" => Some("请前往课堂回放页导出课件。"),
            "copy_link" => Some(
                "请调用 list_files(scope=bhpan, view=shares)（可传对应文件或文件夹 target_ref）直接获取分享链接。",
            ),
            "upload" | "save_received" | "download_received" => {
                Some("请前往北航云盘页上传文件或管理分享。")
            }
            "download" | "preview" | "open" => {
                Some("请前往北航云盘、图书馆云打印或课程作业页打开或下载文件。")
            }
            _ => None,
        };
        if let Some(message) = page {
            return Err(ToolError::new(ErrorCode::Unsupported, message));
        }
        let mut result = plan(
            args,
            input
                .target_ref
                .into_iter()
                .chain(input.destination_ref)
                .collect(),
            "办理文件操作",
        );
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'call>(
        &'call self,
        call: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            let input: FilesCommand = parse(&call.arguments)?;
            let target = call.records.first().map(file).transpose()?;
            let destination = call.records.get(1).map(file).transpose()?;
            if destination.is_some_and(|(scope, folder)| {
                scope != FilesScope::Bhpan || !folder.folder || folder.view == FilesView::Trash
            }) || target.is_some_and(|target| !accepts(&input.action, target))
            {
                return Err(invalid());
            }
            let mut change = Box::new(FileChange {
                action: parse(&call.arguments["action"])?,
                target: target.map(|(_, entry)| entry.clone()),
                destination: destination.map(|(_, entry)| entry.clone()),
                name: input.name.clone(),
                settings: None,
            });
            if matches!(input.action.as_str(), "create_share" | "update_share") {
                change.settings = Some(input.share.unwrap_or_default().settings(
                    change.target.as_ref().map(|file| file.name.as_str()),
                    input.action == "update_share",
                ));
            }
            let settings = change.settings.as_ref().map(|settings| {
                json!([
                    settings.title,
                    settings.expires_at,
                    settings.limited_times,
                    settings.permissions,
                    settings.keep_password
                ])
            });
            let mut prepared = call
                .context
                .prepare_campus(ubaa_tools::backend::CampusWrite::Files(change))
                .await?;
            prepared.canonical_object_key = call.records.first().map_or_else(
                || "bhpan:root".to_owned(),
                |record| record.canonical_object_key.clone(),
            );
            prepared.effect_key = json!([
                input.action,
                input.name,
                destination.map(|(_, entry)| &entry.id),
                settings
            ])
            .to_string();
            prepared
                .confirmation
                .consequence
                .insert_str(0, warning(&input.action));
            Ok(vec![prepared])
        })
    }
}
