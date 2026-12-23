use super::{FilesCommand, file};
use crate::agent::{
    document::Selection,
    protocol::{RefId, ToolError, ToolOutput, ToolProjection, UiCard},
    runtime::{
        CallPlan, ExecutionMode, FileDeliveryCard, FileSource, Invocation, LocalObject,
        OpaqueLocal, PreparedAction, ToolFuture, ToolHandler, ToolRegistry, WorkspaceFile,
        valid_name,
    },
    tools::{invalid, invalid_arg, parse, plan},
};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::sync::Arc;
use ubaa_tools::backend::{
    CampusWrite, FileAction, FileChange, FilesScope, FilesView, SpocSubmitChange,
};

pub(super) fn register(registry: &mut ToolRegistry) {
    registry.register(ReadFile);
    registry.register(Deliver);
    registry.register(Submit);
}
struct ReadFile;
impl ToolHandler for ReadFile {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "read_file".try_into().unwrap(),
            "读取本地附件、云盘、SPOC 课件/作业附件、录播 PPT、图书馆扫描件或链接文件。overview 只看概况，页码从 1 开始，幻灯片或工作表各算一页。默认读 5 页，按原页范围用 next_offset 续读，或从 next_page 翻页。query 搜索正文。",
            json!({
                "type":"object","additionalProperties":false,"required":["target_ref"],
                "properties":{"target_ref":{"type":"string"},"overview":{"type":"boolean"},"page_start":{"type":"integer","minimum":1},"page_end":{"type":"integer","minimum":1},"offset":{"type":"integer","minimum":0},"limit":{"type":"integer","minimum":1,"maximum":12000},"query":{"type":"string"}}
            }),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let selection: Selection = parse(&args)?;
        let target = selection.target_ref.ok_or_else(invalid)?;
        Ok(plan(args, vec![target], "读取文件"))
    }
    fn read<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, ToolProjection> {
        Box::pin(async move {
            let selection = parse(&call.arguments)?;
            let file = call.context.resolve_file(&call.records[0], false)?;
            let doc = call.context.document(&file).await?;
            ToolProjection::new(ToolOutput::ok(doc.select(file.source.name(), &selection)?))
        })
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Items {
    items: Vec<Item>,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    target_ref: Option<RefId>,
    url: Option<String>,
    suggested_name: Option<String>,
}
struct Deliver;
impl ToolHandler for Deliver {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "deliver_files".try_into().unwrap(),
            "向用户展示下载卡，每项只传文件引用 target_ref（支持云盘文件/文件夹、SPOC 课件、录播 PPT、图书馆扫描件等）或链接 url 之一。用户自行选择保存位置。",
            json!({
                "type":"object","required":["items"],"additionalProperties":false,
                "properties":{"items":{"type":"array","minItems":1,"maxItems":20,"items":{"type":"object","additionalProperties":false,"properties":{"target_ref":{"type":"string"},"url":{"type":"string"},"suggested_name":{"type":"string"}}}}}
            }),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: Items = parse(&args)?;
        if !(1..=20).contains(&input.items.len())
            || input.items.iter().any(|i| {
                i.url.is_some() == i.target_ref.is_some()
                    || i.suggested_name.as_deref().is_some_and(|n| !valid_name(n))
            })
        {
            return Err(invalid_arg(
                "请提供 1 到 20 项，每项只填 target_ref 或 url，并使用有效文件名",
            ));
        }
        Ok(plan(
            args,
            input
                .items
                .into_iter()
                .filter_map(|i| i.target_ref)
                .collect(),
            "提供文件下载",
        ))
    }
    fn read<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, ToolProjection> {
        Box::pin(async move {
            let input: Items = parse(&call.arguments)?;
            let mut records = call.records.iter();
            let mut items = vec![];
            for item in input.items {
                let file = if let Some(url) = item.url {
                    call.context.delivery_url(&url).await?
                } else {
                    call.context
                        .resolve_file(records.next().ok_or_else(invalid)?, true)?
                };
                items.push(call.context.deliver(file, item.suggested_name)?);
            }
            let mut projection =
                ToolProjection::new(ToolOutput::ok(json!({"presented":items.len()})))?;
            projection
                .ui_cards
                .push(UiCard::FileDelivery(FileDeliveryCard { items }));
            Ok(projection)
        })
    }
}

pub(super) async fn upload(
    call: &Invocation<'_>,
    input: FilesCommand,
) -> Result<Vec<PreparedAction>, ToolError> {
    let target = if input.target_ref.is_some() {
        let (scope, folder) = file(&call.records[0])?;
        if scope != FilesScope::Bhpan || folder.view != FilesView::Directory || !folder.folder {
            return Err(invalid_arg("上传目标必须是云盘文件夹"));
        }
        Some(folder.clone())
    } else {
        None
    };
    let command = CampusWrite::Files(Box::new(FileChange {
        action: FileAction::Upload,
        target,
        destination: None,
        name: None,
        settings: None,
        print_options: None,
        source_path: None,
        source_name: input.name.clone(),
        source_origin: None,
        source_size: None,
        resolved_name: None,
    }));
    let mut action = prepare_file(call, command, input.source_ref.as_ref(), input.name).await?;
    action.canonical_object_key = input.target_ref.map_or_else(
        || "bhpan:root".into(),
        |_| call.records[0].canonical_object_key.clone(),
    );
    action.effect_key = json!(["upload", input.source_ref]).to_string();
    Ok(vec![action])
}

pub(super) async fn print_submit(
    call: &Invocation<'_>,
    input: FilesCommand,
) -> Result<Vec<PreparedAction>, ToolError> {
    let options = match input.print {
        Some(print) => print.to_core()?,
        None => ubaa_core::facade::cloud_print::PrintOptions {
            color: false,
            paper: -1,
            duplex: 1,
            copies: 1,
            pages: None,
        },
    };
    let command = CampusWrite::Files(Box::new(FileChange {
        action: FileAction::PrintSubmit,
        target: None,
        destination: None,
        name: None,
        settings: None,
        print_options: Some(options),
        source_path: None,
        source_name: input.name.clone(),
        source_origin: None,
        source_size: None,
        resolved_name: None,
    }));
    let mut action = prepare_file(call, command, input.source_ref.as_ref(), input.name).await?;
    action.canonical_object_key = "cloud_print:queue".into();
    action.effect_key = json!([
        "print_submit",
        input.source_ref,
        options.color,
        options.paper,
        options.duplex,
        options.copies,
        options.pages
    ])
    .to_string();
    Ok(vec![action])
}

async fn prepare_file(
    call: &Invocation<'_>,
    mut command: CampusWrite,
    id: Option<&RefId>,
    name: Option<String>,
) -> Result<PreparedAction, ToolError> {
    let source = bind_source(call, &mut command, id, name)?;
    let mut action = call.context.prepare_campus(command).await?;
    if let Some(info) = &mut action.confirmation.file_write {
        info.needs_local_file = source.is_none();
        if info.resolved_name.is_none() {
            info.resolved_name.clone_from(&info.source_name);
        }
        info.source_name = source.as_ref().map(|file| file.source.name().to_owned());
    }
    action.file_source = source;
    Ok(action)
}

fn bind_source(
    call: &Invocation<'_>,
    command: &mut CampusWrite,
    id: Option<&RefId>,
    name: Option<String>,
) -> Result<Option<Arc<WorkspaceFile>>, ToolError> {
    let Some(id) = id else { return Ok(None) };
    let file = call.context.resolve_file(
        call.records
            .iter()
            .find(|r| r.ref_id == *id)
            .ok_or_else(invalid)?,
        false,
    )?;
    let source = &file.source;
    let name = name.unwrap_or_else(|| source.name().into());
    if !valid_name(&name) {
        return Err(invalid_arg("文件名无效"));
    }
    let path = match source {
        FileSource::Local { path, .. } | FileSource::Generated { path, .. } => Some(path.clone()),
        _ => None,
    };
    command.bind_file(path, name, source.size(), source.label());
    Ok(Some(file))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Submission {
    target_ref: RefId,
    source_ref: Option<RefId>,
    name: Option<String>,
}
struct Submit;
impl ToolHandler for Submit {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "submit_assignment".try_into().unwrap(),
            "提交 SPOC 作业。target_ref 来自 list_assignments 或 list_files 的 assignments 视图。可用 source_ref 指定文件并用 name 指定提交名，省略文件时由用户在确认卡选择。",
            json!({
                "type":"object","required":["target_ref"],"additionalProperties":false,"properties":{"target_ref":{"type":"string"},"source_ref":{"type":"string"},"name":{"type":"string"}}
            }),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: Submission = parse(&args)?;
        if input.name.as_deref().is_some_and(|n| !valid_name(n)) {
            return Err(invalid());
        }
        let mut result = plan(
            args,
            std::iter::once(input.target_ref)
                .chain(input.source_ref)
                .collect(),
            "提交 SPOC 作业",
        );
        result.mode = ExecutionMode::Mutating;
        Ok(result)
    }
    fn prepare<'a>(&'a self, call: &'a Invocation<'_>) -> ToolFuture<'a, Vec<PreparedAction>> {
        Box::pin(async move {
            let input: Submission = parse(&call.arguments)?;
            let (course_id, assignment_id) = match &call.records[0].local_payload {
                OpaqueLocal::Object(LocalObject::Assignment(row)) if row.source == "spoc" => row
                    .course_id
                    .clone()
                    .zip(row.assignment_id.clone())
                    .ok_or_else(ToolError::stale)?,
                OpaqueLocal::Object(LocalObject::File {
                    scope: FilesScope::SpocFiles,
                    entry,
                }) if entry.view == FilesView::Assignments => {
                    (entry.parent.clone(), entry.id.clone())
                }
                _ => return Err(invalid_arg("请选择 SPOC 作业")),
            };
            let command = CampusWrite::SpocSubmit(Box::new(SpocSubmitChange {
                course_id,
                assignment_id,
                source_name: input.name.clone(),
                ..Default::default()
            }));
            let mut action =
                prepare_file(call, command, input.source_ref.as_ref(), input.name).await?;
            action.effect_key = "submit".into();
            Ok(vec![action])
        })
    }
}
