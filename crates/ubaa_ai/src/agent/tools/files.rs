mod operations;
use super::{ToolRegistry, invalid, parse, plan, projection};
use crate::agent::runtime::{LocalObject, OpaqueLocal, RefRecord};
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
    operations::register(registry);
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
            "查询云盘文件、图书馆云打印资料，以及老师上传的 SPOC 课程课件与作业（scope=spoc_files）。云盘 view 为 directory、shares、trash；view=shares 返回已有分享，含目标类型（folder、kind 为 folder_share/file_share）、权限（permissions）、有效期（expires_at）、访问次数限制（limited_times）、是否有提取码（has_extract_code）、分享链接（share_link）与提取码（extract_code，如有），也可传文件或文件夹的 target_ref 查询该项的分享记录；云打印 view 为 documents（待打印队列）或 scans（图书馆扫描件，返回的引用可直接传给 read_file、deliver_files 或 manage_files）；SPOC view 为 courses（老师上传的课程课件/资料）或 assignments（作业）。如需查询 SPOC 录播或导出录播回放自动截取的 PPT，请用 list_recordings / read_recording / export_recording_ppt。用 target_ref 进入目录。",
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
                "expires_at",
                "limited_times",
                "permissions",
                "has_extract_code",
            ];
            let entries = data.items.into_iter().map(|entry| {
                let model = json!(entry);
                let record = RefRecord::file(scope, Box::new(entry));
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
    extract_code: Option<String>,
}
impl ShareOptions {
    fn has_any(&self) -> bool {
        self.title.is_some()
            || self.expires_at.is_some()
            || self.limited_times.is_some()
            || self.permissions.is_some()
            || self.extract_code.is_some()
    }
    fn parse_existing_permissions(
        raw: &[String],
    ) -> Option<Vec<ubaa_core::facade::BhpanPermission>> {
        use ubaa_core::facade::BhpanPermission;
        raw.iter()
            .map(|value| match value.as_str() {
                "display" => Some(BhpanPermission::Display),
                "preview" => Some(BhpanPermission::Preview),
                "download" => Some(BhpanPermission::Download),
                "create" => Some(BhpanPermission::Create),
                "modify" => Some(BhpanPermission::Modify),
                _ => None,
            })
            .collect()
    }
    fn settings(
        self,
        target: Option<&FileEntry>,
        update: bool,
    ) -> Result<ubaa_core::facade::BhpanShareSettings, ToolError> {
        use ubaa_core::facade::{BhpanShareSettings, SecretValue};
        let title = match self.title {
            Some(title) => title,
            None => target
                .map(|entry| entry.name.as_str())
                .filter(|value| !value.trim().is_empty())
                .unwrap_or("文件分享")
                .into(),
        };
        let expires_at = match self.expires_at {
            Some(value) => value,
            None if update => target
                .and_then(|entry| entry.expires_at.clone())
                .ok_or_else(|| {
                    super::invalid_arg("原分享缺少有效期信息，请提供 share.expires_at")
                })?,
            None => (chrono::Utc::now() + chrono::Duration::days(7))
                .with_timezone(&chrono_tz::Asia::Shanghai)
                .to_rfc3339_opts(chrono::SecondsFormat::Secs, false),
        };
        let limited_times = match self.limited_times {
            Some(value) => value,
            None if update => target
                .and_then(|entry| entry.limited_times)
                .unwrap_or(BhpanShareSettings::UNLIMITED_TIMES),
            None => BhpanShareSettings::UNLIMITED_TIMES,
        };
        let permissions = match self.permissions {
            Some(perms) if !perms.is_empty() => perms,
            Some(_) => return Err(super::invalid_arg("share.permissions 不能为空")),
            None if update => target
                .and_then(|entry| entry.permissions.as_deref())
                .and_then(Self::parse_existing_permissions)
                .filter(|perms| !perms.is_empty())
                .ok_or_else(|| {
                    super::invalid_arg("原分享缺少权限信息，请提供 share.permissions")
                })?,
            None => {
                return Err(super::invalid_arg(
                    "create_share 必须在 share.permissions 中显式指定权限",
                ));
            }
        };
        let (password, keep_password) = match self.extract_code {
            Some(code) => (SecretValue::new(code.trim()), false),
            None => (SecretValue::new(""), update),
        };
        Ok(BhpanShareSettings {
            title,
            expires_at,
            limited_times,
            permissions,
            password,
            keep_password,
        })
    }
}
#[derive(Deserialize, Default)]
#[serde(deny_unknown_fields)]
struct PrintCommandOptions {
    color: Option<bool>,
    paper: Option<String>,
    duplex: Option<String>,
    copies: Option<u32>,
    page_start: Option<u32>,
    page_end: Option<u32>,
}

impl PrintCommandOptions {
    fn to_core(&self) -> Result<ubaa_core::facade::cloud_print::PrintOptions, ToolError> {
        let paper = match self.paper.as_deref().unwrap_or("original") {
            "original" | "auto" => -1,
            "a4" | "A4" => 9,
            "a3" | "A3" => 8,
            _ => return Err(super::invalid_arg("print.paper 仅支持 original、a4 或 a3")),
        };
        let duplex = match self.duplex.as_deref().unwrap_or("single") {
            "single" | "simplex" => 1,
            "long_edge" | "duplex" => 2,
            "short_edge" => 3,
            _ => {
                return Err(super::invalid_arg(
                    "print.duplex 仅支持 single、long_edge 或 short_edge",
                ));
            }
        };
        let copies = self.copies.unwrap_or(1);
        if !(1..=999).contains(&copies) {
            return Err(super::invalid_arg("print.copies 须在 1 至 999 之间"));
        }
        let pages = match (self.page_start, self.page_end) {
            (None, None) => None,
            (Some(from), Some(to)) if from > 0 && from <= to => Some((from, to)),
            _ => {
                return Err(super::invalid_arg(
                    "print.page_start 和 print.page_end 须同时填写，且起始页从 1 开始且不大于结束页",
                ));
            }
        };
        Ok(ubaa_core::facade::cloud_print::PrintOptions {
            color: self.color.unwrap_or(false),
            paper,
            duplex,
            copies,
            pages,
        })
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FilesCommand {
    source_ref: Option<RefId>,
    share: Option<ShareOptions>,
    print: Option<PrintCommandOptions>,
    action: String,
    target_ref: Option<RefId>,
    destination_ref: Option<RefId>,
    name: Option<String>,
}
const ACTIONS: &[&str] = &[
    "upload",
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
    "print_submit",
    "print_cancel",
    "delete_scan",
];
fn unsupported_page_message(action: &str) -> Option<&'static str> {
    match action {
        "submit_assignment" | "download_submission" => {
            Some("请用 submit_assignment 提交作业，或用 deliver_files 提供下载。")
        }
        "export_ppt" => {
            Some("请用 list_recordings 找到课节后，调用 export_recording_ppt 导出录播 PPT。")
        }
        "copy_link" => Some(
            "请调用 list_files(scope=bhpan, view=shares)（可传对应文件或文件夹 target_ref）直接获取分享链接。",
        ),
        "save_received" | "download_received" => Some("请前往北航云盘页上传文件或管理分享。"),
        "download" | "preview" | "open" => {
            Some("请用 read_file 读取文件，或用 deliver_files 提供下载。")
        }
        _ => None,
    }
}
struct Write;
impl ToolHandler for Write {
    fn definition(&self) -> ToolDefinition {
        let perm_guide = r#"收作业或收集文件默认使用 ["display", "create"]；除非用户明确要求接收者查看或下载已有文件，否则不要授予 download、preview 或 modify。"#;
        ToolDefinition::new(
            "manage_files".try_into().unwrap(),
            format!(
                "按文件引用办理云盘与云打印写操作。upload 用 target_ref 指向云盘文件夹，省略时上传至个人根目录；print_submit 提交图书馆云打印，无需 target_ref，可用 print 设置黑白/彩色、纸张（original/a4/a3）、单双面（single/long_edge/short_edge）、份数和页码范围（默认黑白、原稿大小、单面、1 份、全部页）。upload 与 print_submit 均可用 source_ref 指向已有文件（本地附件、聊天图片、云盘、SPOC 课件、录播 PPT 或扫描件），省略 source_ref 时由用户在确认卡选择本地文件，并可用 name 指定文件名。移动复制须给 destination_ref；create_folder 用 name，省略 target_ref 时在个人云盘根目录新建；改名用 name；upload、create_folder、copy、move 成功后返回 created_ref，可直接用作 create_share 等后续操作的 target_ref，无需再调用 list_files；create_share 须提供 share.permissions（{perm_guide}），其余 share 字段可选（默认文件名作标题、7 天有效、不限次数、无提取码），成功后回执返回 share_link 与 extract_code（如有）；update_share 只需传 share 中要变更的字段，未传字段沿用原分享设置（extract_code 不传保留原提取码、传空串清除、传非空则修改）。"
            ),
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["action"],
                "properties": {
                    "action": {"type": "string", "enum": ACTIONS},
                    "share": {
                        "type": "object",
                        "additionalProperties": false,
                        "properties": {
                            "title": {"type": "string", "description": "分享标题，新建时默认文件名，更新时不传则沿用原标题"},
                            "expires_at": {"type": "string", "format": "date-time", "description": "RFC 3339 到期时间（如 2027-01-31T23:59:59+08:00），新建默认 7 天后，更新时不传沿用原值"},
                            "limited_times": {"type": "integer", "description": "访问次数上限：正整数或 -1（不限）"},
                            "permissions": {
                                "type": "array",
                                "minItems": 1,
                                "description": format!("分享权限列表（create_share 必填）：display=展示/列出文件或目录，preview=在线预览，download=下载，create=向文件夹上传/新建，modify=修改/重命名/替换。{perm_guide}"),
                                "items": {"enum": ["display", "preview", "download", "create", "modify"]}
                            },
                            "extract_code": {"type": "string", "description": "可选提取码：新建不传或空串表示无提取码；更新不传表示保留原提取码，传空串清除提取码，传非空设置新提取码"}
                        }
                    },
                    "print": {
                        "type": "object",
                        "additionalProperties": false,
                        "description": "仅用于 print_submit 的云打印参数",
                        "properties": {
                            "color": {"type": "boolean", "default": false, "description": "是否彩色打印，默认 false（黑白）"},
                            "paper": {"type": "string", "enum": ["original", "a4", "a3"], "default": "original", "description": "纸张：original（原稿大小）、a4 或 a3"},
                            "duplex": {"type": "string", "enum": ["single", "long_edge", "short_edge"], "default": "single", "description": "单双面：single（单面）、long_edge（双面长边翻转）、short_edge（双面短边翻转）"},
                            "copies": {"type": "integer", "minimum": 1, "maximum": 999, "default": 1, "description": "打印份数，默认 1"},
                            "page_start": {"type": "integer", "minimum": 1, "description": "起始页码（从 1 开始，须与 page_end 同时填写）"},
                            "page_end": {"type": "integer", "minimum": 1, "description": "结束页码（不小于 page_start，须与 page_start 同时填写）"}
                        }
                    },
                    "target_ref": {"type": "string"},
                    "source_ref":{"type":"string"},
                    "destination_ref": {"type": "string"},
                    "name": {"type": "string"}
                }
            }),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: FilesCommand = parse(&args)?;
        let action = input.action.as_str();
        if let Some(message) = unsupported_page_message(action) {
            return Err(ToolError::new(ErrorCode::Unsupported, message));
        }
        if !ACTIONS.contains(&action) {
            return Err(super::invalid_detail(format!(
                "action 可选：{}",
                ACTIONS.join("、")
            )));
        }
        if input.share.is_some() && !matches!(action, "create_share" | "update_share") {
            return Err(super::invalid_arg(
                "share 仅用于 create_share 或 update_share",
            ));
        }
        if input.print.is_some() && action != "print_submit" {
            return Err(super::invalid_arg("print 仅用于 print_submit"));
        }
        if action == "print_submit" {
            if let Some(print) = &input.print {
                print.to_core()?;
            }
            if input.target_ref.is_some() {
                return Err(super::invalid_arg("print_submit 无需传 target_ref"));
            }
        }
        if action == "create_share"
            && input
                .share
                .as_ref()
                .and_then(|s| s.permissions.as_ref())
                .is_none_or(Vec::is_empty)
        {
            return Err(super::invalid_arg(
                "create_share 必须在 share.permissions 中显式指定非空权限列表（display/preview/download/create/modify）",
            ));
        }
        if action == "update_share" && !input.share.as_ref().is_some_and(ShareOptions::has_any) {
            return Err(super::invalid_arg(
                "update_share 须在 share 中至少提供一项要修改的字段（title/expires_at/limited_times/permissions/extract_code）",
            ));
        }
        if !matches!(action, "create_folder" | "upload" | "print_submit")
            && input.target_ref.is_none()
            || input.source_ref.is_some() && !matches!(action, "upload" | "print_submit")
            || input.destination_ref.is_some() != matches!(action, "copy" | "move")
            || !matches!(action, "upload" | "print_submit")
                && input.name.is_some() != matches!(action, "create_folder" | "rename")
            || input
                .name
                .as_ref()
                .is_some_and(|text| text.trim().is_empty() || text.contains(['/', '\\']))
        {
            return Err(invalid());
        }
        let title = if action == "print_submit" {
            "提交云打印"
        } else {
            "办理文件操作"
        };
        let mut result = plan(
            args,
            input
                .target_ref
                .into_iter()
                .chain(input.destination_ref)
                .chain(input.source_ref)
                .collect(),
            title,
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
            if input.action == "upload" {
                return operations::upload(call, input).await;
            }
            if input.action == "print_submit" {
                return operations::print_submit(call, input).await;
            }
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
                source_path: None,
                source_name: None,
                source_size: None,
                source_origin: None,
                resolved_name: None,
                settings: None,
                print_options: None,
            });
            if matches!(input.action.as_str(), "create_share" | "update_share") {
                change.settings = Some(
                    input
                        .share
                        .unwrap_or_default()
                        .settings(change.target.as_ref(), input.action == "update_share")?,
                );
            }
            let settings = change.settings.as_ref().map(|settings| {
                json!([
                    settings.title,
                    settings.expires_at,
                    settings.limited_times,
                    settings.permissions,
                    settings.keep_password,
                    !settings.password.expose_secret().is_empty()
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
