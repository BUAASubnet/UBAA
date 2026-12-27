mod operations;
use super::{ToolRegistry, invalid, invalid_arg, parse, plan, projection};
use crate::agent::runtime::valid_name;
use crate::agent::runtime::{LocalObject, OpaqueLocal, RefRecord};
use crate::agent::{
    protocol::{ErrorCode, RefId, ToolError, ToolProjection},
    runtime::{CallPlan, ExecutionMode, Invocation, PreparedAction, ToolFuture, ToolHandler},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_tools::backend::{FileAction, FileChange, FileEntry, FilesRequest, FilesScope, FilesView};
pub(super) fn register(registry: &mut ToolRegistry) {
    operations::register(registry);
    registry.register(Read);
    registry.register(Drive);
    registry.register(Share);
    registry.register(Print);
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
            "files_list".try_into().unwrap(),
            "按 scope 和 view 查文件。bhpan 用 directory（target_ref 进入目录）、trash 或 shares（可按文件/文件夹 target_ref 查分享类型、权限、有效期、次数、链接及提取码）。cloud_print 用 documents 查队列、scans 查扫描件。spoc_files 用 courses 查教师课件、assignments 查作业，录播课节用 recording_list。文件引用可交给 files_read、files_deliver 或文件操作的 source_ref。",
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
            return Err(invalid_arg(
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
fn accepts(action: FileAction, (scope, target): (FilesScope, &FileEntry)) -> bool {
    match action {
        FileAction::PrintCancel => {
            scope == FilesScope::CloudPrint && target.view == FilesView::Documents
        }
        FileAction::DeleteScan => {
            scope == FilesScope::CloudPrint && target.view == FilesView::Scans
        }
        FileAction::DeleteForever | FileAction::Restore => {
            scope == FilesScope::Bhpan && target.view == FilesView::Trash
        }
        FileAction::UpdateShare | FileAction::CancelShare => {
            scope == FilesScope::Bhpan && target.view == FilesView::Shares
        }
        FileAction::CreateFolder => {
            scope == FilesScope::Bhpan && target.view == FilesView::Directory && target.folder
        }
        _ => scope == FilesScope::Bhpan && target.view == FilesView::Directory,
    }
}

fn warning(action: FileAction) -> &'static str {
    match action {
        FileAction::DeleteForever | FileAction::DeleteScan => "高风险：永久删除后无法恢复。",
        FileAction::CancelShare => "高风险：取消后原分享链接失效。",
        _ => "",
    }
}

#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum ShareCommand {
    Create(ShareOptions),
    Update(ShareOptions),
    Cancel { target_ref: RefId },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ShareOptions {
    target_ref: RefId,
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
                .ok_or_else(|| invalid_arg("原分享缺少有效期信息，请提供 expires_at"))?,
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
            Some(_) => return Err(invalid_arg("permissions 不能为空")),
            None if update => target
                .and_then(|entry| entry.permissions.as_deref())
                .and_then(Self::parse_existing_permissions)
                .filter(|perms| !perms.is_empty())
                .ok_or_else(|| invalid_arg("原分享缺少权限信息，请提供 permissions"))?,
            None => {
                return Err(invalid_arg("创建分享必须指定 permissions"));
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
#[derive(Deserialize)]
#[serde(tag = "action", rename_all = "snake_case", deny_unknown_fields)]
enum PrintCommand {
    Submit(PrintCommandOptions),
    Cancel { target_ref: RefId },
    DeleteScan { target_ref: RefId },
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PrintCommandOptions {
    source_ref: Option<RefId>,
    name: Option<String>,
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
            _ => return Err(invalid_arg("paper 仅支持 original、a4 或 a3")),
        };
        let duplex = match self.duplex.as_deref().unwrap_or("single") {
            "single" | "simplex" => 1,
            "long_edge" | "duplex" => 2,
            "short_edge" => 3,
            _ => {
                return Err(invalid_arg("duplex 仅支持 single、long_edge 或 short_edge"));
            }
        };
        let copies = self.copies.unwrap_or(1);
        if !(1..=999).contains(&copies) {
            return Err(invalid_arg("copies 须在 1 至 999 之间"));
        }
        let pages = match (self.page_start, self.page_end) {
            (None, None) => None,
            (Some(from), Some(to)) if from > 0 && from <= to => Some((from, to)),
            _ => {
                return Err(invalid_arg(
                    "page_start 和 page_end 须同时填写，且起始页从 1 开始且不大于结束页",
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
struct DriveCommand {
    source_ref: Option<RefId>,
    action: FileAction,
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
];
fn unsupported_page_message(action: &str) -> Option<&'static str> {
    match action {
        "submit_assignment" | "files_submit_assignment" | "download_submission" => {
            Some("请用 files_submit_assignment 提交作业，或用 files_deliver 提供下载。")
        }
        "export_ppt" => {
            Some("请用 recording_list 找到课节后，调用 recording_export_ppt 导出录播 PPT。")
        }
        "export_notes" | "export_transcript" | "export_summary" | "export_chapters" => Some(
            "请用 recording_list 找到课节后，调用 recording_export_notes 导出录播摘要、章节或逐字稿。",
        ),
        "copy_link" => Some(
            "请调用 files_list(scope=bhpan, view=shares)（可传对应文件或文件夹 target_ref）直接获取分享链接。",
        ),
        "save_received" | "download_received" => Some("请前往北航云盘页上传文件或管理分享。"),
        "download" | "preview" | "open" => {
            Some("请用 files_read 读取文件，或用 files_deliver 提供下载。")
        }
        _ => None,
    }
}

struct Drive;
impl ToolHandler for Drive {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "files_manage_drive".try_into().unwrap(),
            "管理云盘。upload 和 create_folder 用 target_ref 指定文件夹，默认个人根目录。上传可用 source_ref 指向附件、聊天图片、云盘文件、SPOC 课件、录播 PPT、录播笔记或扫描件，省略时在确认卡选文件。新建目录、改名须传 name，上传可指定 name。移动、复制须给 destination_ref。上传、新建、移动、复制返回的 created_ref 可直接交给 files_manage_share，无需重查。恢复或永久删除用回收站引用。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{
                "action":{"type":"string","enum":ACTIONS},
                "target_ref":{"type":"string"},"source_ref":{"type":"string"},
                "destination_ref":{"type":"string"},"name":{"type":"string"}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let action = args["action"].as_str().ok_or_else(invalid)?;
        if let Some(message) = unsupported_page_message(action) {
            return Err(ToolError::new(ErrorCode::Unsupported, message));
        }
        if !ACTIONS.contains(&action) {
            return Err(super::invalid_detail(format!(
                "action 可选：{}",
                ACTIONS.join("、")
            )));
        }
        let input: DriveCommand = parse(&args)?;
        if !matches!(action, "create_folder" | "upload") && input.target_ref.is_none()
            || input.source_ref.is_some() && action != "upload"
            || input.destination_ref.is_some() != matches!(action, "copy" | "move")
            || action != "upload"
                && input.name.is_some() != matches!(action, "create_folder" | "rename")
            || input.name.as_deref().is_some_and(|name| !valid_name(name))
        {
            return Err(invalid());
        }
        let refs = input
            .target_ref
            .into_iter()
            .chain(input.destination_ref)
            .chain(input.source_ref)
            .collect();
        let mut result = plan(args, refs, "管理云盘文件");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }

    fn prepare<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, Vec<PreparedAction>> {
        Box::pin(async move {
            let input: DriveCommand = parse(&call.arguments)?;
            if input.action == FileAction::Upload {
                return operations::upload(call, input).await;
            }
            prepare_change(call, input.action, input.name, None).await
        })
    }
}

struct Share;
impl ToolHandler for Share {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "files_manage_share".try_into().unwrap(),
            r#"创建云盘分享用文件或文件夹引用，须指定 permissions。收作业或收集文件默认用 ["display","create"]，仅在用户明确要求时授予下载、预览或修改权限。新建默认文件名作标题、7 天有效、不限次数、无提取码。更新或取消用 files_list(scope=bhpan, view=shares) 返回的分享引用。更新只传要改的字段。成功回执含 share_link 和可用的 extract_code。"#,
            json!({"type":"object","additionalProperties":false,"required":["action","target_ref"],"properties":{
                "action":{"type":"string","enum":["create","update","cancel"]},
                "target_ref":{"type":"string"},
                "title":{"type":"string","description":"分享标题"},
                "expires_at":{"type":"string","format":"date-time","description":"RFC 3339 到期时间"},
                "limited_times":{"type":"integer","description":"访问次数上限，正整数或 -1（不限）"},
                "permissions":{"type":"array","minItems":1,"description":"display 展示/列出，preview 在线预览，download 下载，create 向文件夹上传/新建，modify 修改/重命名/替换","items":{"enum":["display","preview","download","create","modify"]}},
                "extract_code":{"type":"string","description":"更新时省略保留原提取码，空串清除，非空替换"}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let target = match parse(&args)? {
            ShareCommand::Create(options) => {
                if options.permissions.as_ref().is_none_or(Vec::is_empty) {
                    return Err(invalid_arg("创建分享必须指定非空权限列表 permissions"));
                }
                options.target_ref
            }
            ShareCommand::Update(options) => {
                if !options.has_any() {
                    return Err(invalid_arg("更新分享至少提供一项要修改的字段"));
                }
                if options.permissions.as_ref().is_some_and(Vec::is_empty) {
                    return Err(invalid_arg("permissions 不能为空"));
                }
                options.target_ref
            }
            ShareCommand::Cancel { target_ref } => target_ref,
        };
        let mut result = plan(args, vec![target], "管理云盘分享");
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }

    fn prepare<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, Vec<PreparedAction>> {
        Box::pin(async move {
            let (action, share) = match parse(&call.arguments)? {
                ShareCommand::Create(options) => (FileAction::CreateShare, Some(options)),
                ShareCommand::Update(options) => (FileAction::UpdateShare, Some(options)),
                ShareCommand::Cancel { .. } => (FileAction::CancelShare, None),
            };
            prepare_change(call, action, None, share).await
        })
    }
}

struct Print;
impl ToolHandler for Print {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "files_manage_print".try_into().unwrap(),
            "图书馆云打印。submit 可传文件引用 source_ref 和文件名 name，省略引用则在确认卡选文件。默认黑白、原稿大小、单面、1 份、全部页，指定范围须同时填起止页。cancel 用打印队列引用，delete_scan 用扫描件引用，均只传 action 和 target_ref。",
            json!({"type":"object","additionalProperties":false,"required":["action"],"properties":{
                "action":{"type":"string","enum":["submit","cancel","delete_scan"]},
                "target_ref":{"type":"string"},"source_ref":{"type":"string"},"name":{"type":"string"},
                "color":{"type":"boolean","default":false,"description":"是否彩色打印"},
                "paper":{"type":"string","enum":["original","a4","a3"],"default":"original"},
                "duplex":{"type":"string","enum":["single","long_edge","short_edge"],"default":"single","description":"单面、双面长边翻转或短边翻转"},
                "copies":{"type":"integer","minimum":1,"maximum":999,"default":1},
                "page_start":{"type":"integer","minimum":1},
                "page_end":{"type":"integer","minimum":1}
            }}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let (target, title) = match parse(&args)? {
            PrintCommand::Submit(options) => {
                options.to_core()?;
                if options
                    .name
                    .as_deref()
                    .is_some_and(|name| !valid_name(name))
                {
                    return Err(invalid_arg("文件名无效"));
                }
                (options.source_ref, "提交云打印")
            }
            PrintCommand::Cancel { target_ref } => (Some(target_ref), "取消云打印"),
            PrintCommand::DeleteScan { target_ref } => (Some(target_ref), "删除扫描件"),
        };
        let mut result = plan(args, target.into_iter().collect(), title);
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }

    fn prepare<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, Vec<PreparedAction>> {
        Box::pin(async move {
            let action = match parse(&call.arguments)? {
                PrintCommand::Submit(options) => {
                    return operations::print_submit(call, options).await;
                }
                PrintCommand::Cancel { .. } => FileAction::PrintCancel,
                PrintCommand::DeleteScan { .. } => FileAction::DeleteScan,
            };
            prepare_change(call, action, None, None).await
        })
    }
}

async fn prepare_change(
    call: &Invocation<'_>,
    action: FileAction,
    name: Option<String>,
    share: Option<ShareOptions>,
) -> Result<Vec<PreparedAction>, ToolError> {
    let target = call.records.first().map(file).transpose()?;
    let destination = call.records.get(1).map(file).transpose()?;
    if destination.is_some_and(|(scope, folder)| {
        scope != FilesScope::Bhpan || !folder.folder || folder.view != FilesView::Directory
    }) || target.is_some_and(|target| !accepts(action, target))
    {
        return Err(invalid());
    }
    let target = target.map(|(_, entry)| entry);
    let settings = share
        .map(|options| options.settings(target, action == FileAction::UpdateShare))
        .transpose()?;
    let effect_key = json!([
        action,
        name,
        destination.map(|(_, entry)| &entry.id),
        settings.as_ref().map(|settings| json!([
            settings.title,
            settings.expires_at,
            settings.limited_times,
            settings.permissions,
            settings.keep_password,
            !settings.password.expose_secret().is_empty()
        ]))
    ])
    .to_string();
    let change = Box::new(FileChange {
        action,
        target: target.cloned(),
        destination: destination.map(|(_, entry)| entry.clone()),
        name,
        source_path: None,
        source_name: None,
        source_size: None,
        source_origin: None,
        resolved_name: None,
        settings,
        print_options: None,
    });
    let mut prepared = call
        .context
        .prepare_campus(ubaa_tools::backend::CampusWrite::Files(change))
        .await?;
    prepared.canonical_object_key = call.records.first().map_or_else(
        || "bhpan:root".to_owned(),
        |record| record.canonical_object_key.clone(),
    );
    prepared.effect_key = effect_key;
    prepared
        .confirmation
        .consequence
        .insert_str(0, warning(action));
    Ok(vec![prepared])
}
