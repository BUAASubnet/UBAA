use self::index::{Recording, TranscriptIndex, TranscriptScope};
use super::{coverage, invalid, page, parse, plan};
use crate::agent::runtime::{FileDeliveryCard, LocalObject, valid_name};
use crate::agent::{
    protocol::{RefId, ToolError, ToolOutput, ToolProjection, UiCard, UntrustedContent},
    runtime::{CallPlan, Invocation, OpaqueLocal, RefKind, RefRecord, ToolFuture, ToolHandler},
};
use crate::{HistoryCardKind, HistoryRow, RecordingPoint};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::num::NonZeroU32;
use ubaa_core::facade::{
    ClassroomNotesExportOptions, ClassroomNotesFormat, ClassroomNotesMetadata, ClassroomStatus,
};
use ubaa_tools::backend::{
    CampusFacts, FilesRequest, FilesScope, FilesView, ReadQuery, RecordingFacts,
    RecordingNotesExportOptions, RecordingQuery, RecordingSlideExportOptions,
};

pub(super) struct List;
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ListInput {
    target_ref: Option<RefId>,
    course_query: Option<String>,
    page: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
}
impl ToolHandler for List {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "recording_list".try_into().unwrap(),
            "列出 SPOC 录播课程，传课程 target_ref 或 course_query 关键词查整学期课节。课节引用用于 recording_read、recording_export_notes 或 recording_export_ppt。教师上传的课件用 files_list(scope=spoc_files)。",
            json!({"type":"object","additionalProperties":false,"properties":{"target_ref":{"type":"string"},"course_query":{"type":"string"},"page":{"type":"integer","minimum":1},"limit":{"type":"integer","minimum":1}}}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: ListInput = parse(&args)?;
        if input
            .course_query
            .is_some_and(|name| name.trim().is_empty() || input.target_ref.is_some())
        {
            return Err(super::invalid_arg(
                "请传非空课程关键词 course_query 或课程 target_ref，不能同时传入",
            ));
        }
        Ok(plan(
            args,
            input.target_ref.into_iter().collect(),
            "查询录播课程与课节",
        ))
    }
    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let input: ListInput = parse(&call.arguments)?;
            let course = if let Some(record) = call.records.first() {
                let OpaqueLocal::Object(LocalObject::RecordingCourse(value)) =
                    &record.local_payload
                else {
                    return Err(invalid());
                };
                if record.kind != RefKind::Object("recording_course".into()) {
                    return Err(super::invalid_arg("请使用 recording_list 返回的课程引用"));
                }
                value.clone()
            } else {
                let files = call
                    .context
                    .read_files(FilesRequest {
                        scope: FilesScope::SpocFiles,
                        view: Some(FilesView::Courses),
                        target: None,
                    })
                    .await?;
                let keyword = input
                    .course_query
                    .as_deref()
                    .unwrap_or_default()
                    .trim()
                    .to_lowercase();
                let mut courses: Vec<_> = files
                    .items
                    .into_iter()
                    .filter(|row| {
                        row.kind == "course" && row.name.to_lowercase().contains(&keyword)
                    })
                    .collect();
                if keyword.is_empty() || courses.len() != 1 {
                    let rows = courses
                        .into_iter()
                        .map(|course| {
                            let record = RefRecord::new(
                                RefKind::Object("recording_course".into()),
                                course.id.clone(),
                                OpaqueLocal::Object(LocalObject::RecordingCourse(
                                    course.id.clone(),
                                )),
                            );
                            let title = UntrustedContent::new(course.name);
                            let item = json!({"kind":"course","ref":record.ref_id,"title":title});
                            (item, Some(record))
                        })
                        .collect();
                    return page(rows, input.page, input.limit, vec![]);
                }
                courses.remove(0).id
            };
            let query = RecordingQuery::Catalog(course.clone());
            let CampusFacts::Recording(RecordingFacts::Catalog(catalog)) = call
                .context
                .campus_facts(ReadQuery::Recording(query))
                .await?
            else {
                return Err(ToolError::unavailable());
            };
            list(&course, catalog, input.page, input.limit)
        })
    }
}

mod index;
mod pages;
#[cfg(test)]
mod tests;
mod vision;

fn clean(text: &str, recording: &Recording) -> String {
    if recording.resource_guid.is_empty() {
        text.to_owned()
    } else {
        text.replace(&recording.resource_guid, "[已隐藏]")
    }
}

pub(super) struct Read;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Input {
    mode: Option<String>,
    target_ref: RefId,
    query: Option<String>,
    start_secs: Option<u32>,
    end_secs: Option<u32>,
    offset: Option<usize>,
    max_chars: Option<usize>,
    pages: Option<Vec<u32>>,
}

fn non_replay_reason(status: &str) -> &'static str {
    match status {
        "Live" => "正在直播",
        "Upcoming" => "尚未开始",
        "NoReplay" => "没有回放",
        _ => "暂不可回放",
    }
}

impl ToolHandler for Read {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "recording_read".try_into().unwrap(),
            "按 recording_list 课节引用读录播。overview 查摘要、关键词、章节与问答；search_transcript 用 query 查逐字稿；read_transcript 按起止秒精读，offset 为字符偏移，用 next_offset 续读（最多一万字）。slides 默认列 PPT 时间轴，传 1 至 3 个从 1 开始的页码识别图片文字。导出完整摘要/章节/逐字稿文件请直接调用 recording_export_notes（不要用 read_transcript 分页搬运），整节 PPT 导出用 recording_export_ppt。仅引用返回的时间点。",
            json!({"type":"object","additionalProperties":false,"required":["target_ref"],"properties":{"mode":{"enum":["overview","search_transcript","read_transcript","slides"],"default":"overview"},"target_ref":{"type":"string"},"query":{"type":"string","maxLength":80},"start_secs":{"type":"integer","minimum":0},"end_secs":{"type":"integer","minimum":0},"offset":{"type":"integer","minimum":0},"max_chars":{"type":"integer","minimum":1,"maximum":10000,"default":10000},"pages":{"type":"array","minItems":1,"maxItems":3,"items":{"type":"integer","minimum":1}}}}),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: Input = parse(&args)?;
        let mode = input.mode.as_deref().unwrap_or("overview");
        if input.pages.as_ref().is_some_and(|pages| {
            mode != "slides" || !(1..=3).contains(&pages.len()) || pages.contains(&0)
        }) {
            return Err(super::invalid_arg(
                "slides 每次请传 1 至 3 个从 1 开始的页码，更多页请分批读取",
            ));
        }
        if (mode != "read_transcript"
            && (input.start_secs.is_some()
                || input.end_secs.is_some()
                || input.offset.is_some()
                || input.max_chars.is_some()))
            || input.max_chars == Some(0)
            || input
                .end_secs
                .is_some_and(|end| end <= input.start_secs.unwrap_or(0))
        {
            return Err(super::invalid_arg(
                "仅 read_transcript 可指定区间和偏移，结束秒须大于开始秒，max_chars 须为正数",
            ));
        }
        let title = match (
            input.mode.as_deref().unwrap_or("overview"),
            input.query.as_deref(),
        ) {
            ("slides", None) => "读取课堂幻灯片",
            ("read_transcript", None) => "精读逐字稿",
            ("overview", None) => "读取课节摘要",
            ("search_transcript", Some(query))
                if !query.trim().is_empty()
                    && !query.contains('\0')
                    && query.chars().count() <= 80 =>
            {
                "检索课节字幕"
            }
            _ => {
                return Err(super::invalid_arg(
                    "overview 不传 query；search_transcript 需要 1 至 80 字的 query",
                ));
            }
        };
        Ok(plan(args, vec![input.target_ref], title))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let input: Input = parse(&call.arguments)?;
            let record = call.records.first().ok_or_else(invalid)?;
            let OpaqueLocal::Object(LocalObject::RecordingSession {
                kcid,
                course_id,
                sub_id,
                status,
                ..
            }) = record.local_payload.clone()
            else {
                return Err(invalid());
            };
            if record.kind != RefKind::Object("recording".into()) {
                return Err(invalid());
            }
            if status != "Replay" {
                let reason = non_replay_reason(status);
                return ToolProjection::new(ToolOutput::ok(
                    json!({"status":status,"message":format!("该课节{reason}，暂无回放摘要与逐字稿")}),
                ));
            }
            let query = if input.mode.as_deref() == Some("slides") {
                RecordingQuery::Slides {
                    course_id: course_id.clone(),
                    sub_id: sub_id.clone(),
                    pages: input.pages.clone(),
                }
            } else if input.query.is_some() || input.mode.as_deref() == Some("read_transcript") {
                RecordingQuery::Transcript {
                    course_id: course_id.clone(),
                    sub_id: sub_id.clone(),
                }
            } else {
                RecordingQuery::Overview {
                    course_id: course_id.clone(),
                    sub_id: sub_id.clone(),
                }
            };
            let binding = call.context.binding()?;
            let CampusFacts::Recording(data) = call
                .context
                .campus_facts(ReadQuery::Recording(query))
                .await?
            else {
                return Err(ToolError::unavailable());
            };
            let mut evidence = Evidence {
                kcid,
                ..Evidence::default()
            };
            let recording = |resource_guid| Recording {
                course_id,
                sub_id,
                resource_guid,
            };
            match (data, input.query.as_deref()) {
                (RecordingFacts::Slides(guid, total, rows), None) => {
                    pages::slides(call, &recording(guid), total, rows).await
                }
                (RecordingFacts::Transcript(guid, transcript), None) => {
                    pages::transcript(&input, &recording(guid), &transcript)
                }
                (RecordingFacts::Overview(guid, summary, count), None) => {
                    if let Some(summary) = summary {
                        evidence.summary(&recording(guid), summary);
                    } else {
                        evidence.partial = true;
                    }
                    let mut result = evidence.finish()?;
                    if let Some(data) = &mut result.model_view.data {
                        data["slide_count"] = json!(count);
                    }
                    Ok(result)
                }
                (RecordingFacts::Transcript(resource_guid, transcript), Some(query)) => {
                    let scope = TranscriptScope {
                        account: binding.guard.ok_or_else(ToolError::stale)?.into(),
                        recording: recording(resource_guid),
                    };
                    let result = TranscriptIndex::build(&scope, &transcript)
                        .and_then(|index| index.search(&scope, query))
                        .map_err(|_| ToolError::unavailable())?;
                    for hit in result {
                        evidence.add(&scope.recording, "字幕", &hit.excerpt, Some(hit.begin_ms));
                    }
                    evidence.finish()
                }
                (
                    RecordingFacts::Catalog(_)
                    | RecordingFacts::Summary(..)
                    | RecordingFacts::ExportedSlides(_)
                    | RecordingFacts::ExportedNotes(_),
                    _,
                )
                | (RecordingFacts::Slides(..) | RecordingFacts::Overview(..), Some(_)) => {
                    Err(ToolError::unavailable())
                }
            }
        })
    }
}

pub(super) struct ExportPpt;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ExportPptInput {
    target_ref: RefId,
    exclude_signin: Option<bool>,
    exclude_dark_blank: Option<bool>,
    fold_duplicates: Option<bool>,
    exclude_other_qr: Option<bool>,
    pages: Option<Vec<u32>>,
    suggested_name: Option<String>,
}

fn recording_ppt_filename(suggested: Option<&str>, session_title: &str) -> String {
    if let Some(name) = suggested.map(str::trim).filter(|n| !n.is_empty()) {
        return if name.to_lowercase().ends_with(".pdf") {
            name.to_owned()
        } else {
            format!("{name}.pdf")
        };
    }
    let cleaned: String = session_title
        .trim()
        .chars()
        .map(|ch| {
            if matches!(
                ch,
                '/' | '\\' | '\0' | '\r' | '\n' | ':' | '*' | '?' | '"' | '<' | '>' | '|'
            ) {
                '_'
            } else {
                ch
            }
        })
        .take(48)
        .collect();
    let base = cleaned.trim_matches(['_', '.', ' ']);
    if base.is_empty() {
        "SPOC录播PPT.pdf".into()
    } else {
        format!("{base}_录播PPT.pdf")
    }
}

impl ToolHandler for ExportPpt {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "recording_export_ppt".try_into().unwrap(),
            "将 SPOC 录播自动截取的 PPT 导出为 PDF，展示下载卡并返回可上传云盘或云打印的文件引用 ref。默认去掉签到页、黑屏和连续重复页。教师课件用 files_list(scope=spoc_files)。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["target_ref"],
                "properties": {
                    "target_ref": {"type": "string", "description": "recording_list 返回的录播课节引用"},
                    "exclude_signin": {"type": "boolean", "default": true, "description": "是否排除 iClass 扫码签到页"},
                    "exclude_dark_blank": {"type": "boolean", "default": true, "description": "是否排除黑屏或空白页"},
                    "fold_duplicates": {"type": "boolean", "default": true, "description": "是否折叠连续重复页（保留每组最后一张）"},
                    "exclude_other_qr": {"type": "boolean", "default": false, "description": "是否排除其他二维码页"},
                    "pages": {
                        "type": "array",
                        "minItems": 1,
                        "items": {"type": "integer", "minimum": 1},
                        "description": "可选：手动指定要导出的 1 开始页码列表（指定后按原顺序导出，不套用自动过滤）"
                    },
                    "suggested_name": {"type": "string", "description": "可选：导出 PDF 文件名（默认按课节标题生成）"}
                }
            }),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: ExportPptInput = parse(&args)?;
        if input
            .pages
            .as_ref()
            .is_some_and(|pages| pages.is_empty() || pages.contains(&0))
        {
            return Err(super::invalid_arg("pages 须为非空且从 1 开始的页码列表"));
        }
        if input
            .suggested_name
            .as_deref()
            .is_some_and(|name| !valid_name(name))
        {
            return Err(super::invalid_arg("suggested_name 不是有效文件名"));
        }
        Ok(plan(args, vec![input.target_ref], "导出录播 PPT"))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let input: ExportPptInput = parse(&call.arguments)?;
            let record = call.records.first().ok_or_else(invalid)?;
            let OpaqueLocal::Object(LocalObject::RecordingSession {
                course_id,
                sub_id,
                title,
                status,
                ..
            }) = record.local_payload.clone()
            else {
                return Err(super::invalid_arg(
                    "请使用 recording_list 返回的录播课节引用",
                ));
            };
            if record.kind != RefKind::Object("recording".into()) {
                return Err(super::invalid_arg(
                    "请使用 recording_list 返回的录播课节引用",
                ));
            }
            if status != "Replay" {
                let reason = non_replay_reason(status);
                return ToolProjection::new(ToolOutput::ok(json!({
                    "status": status,
                    "message": format!("该课节{reason}，暂无可导出的录播 PPT")
                })));
            }
            let file_name = recording_ppt_filename(input.suggested_name.as_deref(), &title);
            let cached = call.context.allocate_workspace_file(&file_name)?;
            let query = RecordingQuery::ExportSlides {
                course_id,
                sub_id,
                options: RecordingSlideExportOptions {
                    exclude_signin: input.exclude_signin.unwrap_or(true),
                    exclude_dark_blank: input.exclude_dark_blank.unwrap_or(true),
                    fold_duplicates: input.fold_duplicates.unwrap_or(true),
                    exclude_other_qr: input.exclude_other_qr.unwrap_or(false),
                    pages: input.pages,
                    dest_path: cached.path.clone(),
                },
            };
            let CampusFacts::Recording(RecordingFacts::ExportedSlides(exported)) = call
                .context
                .campus_facts(ReadQuery::Recording(query))
                .await?
            else {
                return Err(ToolError::unavailable());
            };
            let (file_record, workspace_file) = call.context.register_generated_file(
                cached,
                file_name.clone(),
                exported.byte_len,
                "SPOC 录播 PPT",
            )?;
            let delivery = call
                .context
                .deliver(workspace_file, Some(file_name.clone()))?;
            let mut projection = ToolProjection::new(ToolOutput::ok(json!({
                "ref": file_record.ref_id,
                "name": file_name,
                "source": "SPOC 录播 PPT",
                "byte_len": exported.byte_len,
                "total_slides": exported.total_slides,
                "exported_pages": exported.exported_pages,
                "skipped_signin": exported.skipped_signin,
                "skipped_dark_blank": exported.skipped_dark_blank,
                "skipped_duplicate": exported.skipped_duplicate,
                "skipped_other_qr": exported.skipped_other_qr,
                "failed_downloads": exported.failed_downloads,
                "presented": 1
            })))?;
            projection
                .ui_cards
                .push(UiCard::FileDelivery(FileDeliveryCard {
                    items: vec![delivery],
                }));
            Ok(projection)
        })
    }
}

pub(super) struct ExportNotes;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ExportNotesInput {
    target_ref: RefId,
    sections: Option<Vec<String>>,
    format: Option<String>,
    include_timestamps: Option<bool>,
    suggested_name: Option<String>,
}

const fn notes_extension(format: ClassroomNotesFormat) -> &'static str {
    match format {
        ClassroomNotesFormat::Markdown => "md",
        ClassroomNotesFormat::Text => "txt",
        ClassroomNotesFormat::Srt => "srt",
    }
}

const fn notes_format_label(format: ClassroomNotesFormat) -> &'static str {
    match format {
        ClassroomNotesFormat::Markdown => "markdown",
        ClassroomNotesFormat::Text => "txt",
        ClassroomNotesFormat::Srt => "srt",
    }
}

fn parse_notes_options(input: &ExportNotesInput) -> Result<ClassroomNotesExportOptions, ToolError> {
    let format = match input.format.as_deref().unwrap_or("markdown") {
        "markdown" => ClassroomNotesFormat::Markdown,
        "txt" => ClassroomNotesFormat::Text,
        "srt" => ClassroomNotesFormat::Srt,
        _ => return Err(super::invalid_arg("format 须为 markdown、txt 或 srt")),
    };
    let (include_summary, include_chapters, include_transcript) = match input.sections.as_deref() {
        None => match format {
            ClassroomNotesFormat::Srt => (false, false, true),
            ClassroomNotesFormat::Markdown | ClassroomNotesFormat::Text => (true, true, true),
        },
        Some([]) => {
            return Err(super::invalid_arg(
                "sections 不能为空，可选 summary、chapters、transcript",
            ));
        }
        Some(list) => {
            let (mut summary, mut chapters, mut transcript) = (false, false, false);
            for item in list {
                match item.as_str() {
                    "summary" => summary = true,
                    "chapters" => chapters = true,
                    "transcript" => transcript = true,
                    _ => {
                        return Err(super::invalid_arg(
                            "sections 仅支持 summary、chapters、transcript",
                        ));
                    }
                }
            }
            if format == ClassroomNotesFormat::Srt && (summary || chapters || !transcript) {
                return Err(super::invalid_arg(
                    "srt 字幕格式仅支持导出逐字稿（transcript），请省略 sections 或仅传 [\"transcript\"]",
                ));
            }
            (summary, chapters, transcript)
        }
    };
    Ok(ClassroomNotesExportOptions {
        format,
        include_summary,
        include_chapters,
        include_transcript,
        include_timestamps: input.include_timestamps.unwrap_or(true),
    })
}

fn recording_notes_filename(
    suggested: Option<&str>,
    fallback: &str,
    format: ClassroomNotesFormat,
) -> String {
    let ext = notes_extension(format);
    if let Some(name) = suggested.map(str::trim).filter(|name| !name.is_empty()) {
        let suffix = format!(".{ext}");
        return if name.to_lowercase().ends_with(&suffix) {
            name.to_owned()
        } else {
            format!("{name}{suffix}")
        };
    }
    fallback.to_owned()
}

impl ToolHandler for ExportNotes {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "recording_export_notes".try_into().unwrap(),
            "将 SPOC 录播的摘要（含总结、关键词与问答）、章节和逐字稿导出为 Markdown (.md)、纯文本 (.txt) 或字幕 (.srt) 文件，展示下载卡并返回可上传云盘或交付的文件引用 ref。导出完整逐字稿或笔记文件请直接调用本工具，不要用 recording_read(mode=read_transcript) 分页搬运。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["target_ref"],
                "properties": {
                    "target_ref": {"type": "string", "description": "recording_list 返回的录播课节引用"},
                    "sections": {
                        "type": "array",
                        "minItems": 1,
                        "items": {"type": "string", "enum": ["summary", "chapters", "transcript"]},
                        "description": "可选：要导出的内容，默认全部导出（summary=摘要/关键词/问答，chapters=章节，transcript=逐字稿）。format=srt 时仅支持 transcript"
                    },
                    "format": {
                        "type": "string",
                        "enum": ["markdown", "txt", "srt"],
                        "default": "markdown",
                        "description": "导出格式：markdown (.md)、txt (.txt) 或 srt (.srt 字幕)"
                    },
                    "include_timestamps": {
                        "type": "boolean",
                        "default": true,
                        "description": "是否在 markdown 或 txt 中包含时间戳（srt 始终包含时间轴）"
                    },
                    "suggested_name": {"type": "string", "description": "可选：导出文件名（自动补齐对应扩展名）"}
                }
            }),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let input: ExportNotesInput = parse(&args)?;
        let _ = parse_notes_options(&input)?;
        if input
            .suggested_name
            .as_deref()
            .is_some_and(|name| !valid_name(name))
        {
            return Err(super::invalid_arg("suggested_name 不是有效文件名"));
        }
        Ok(plan(args, vec![input.target_ref], "导出录播笔记"))
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let input: ExportNotesInput = parse(&call.arguments)?;
            let options = parse_notes_options(&input)?;
            let record = call.records.first().ok_or_else(invalid)?;
            let OpaqueLocal::Object(LocalObject::RecordingSession {
                course_id,
                course_title,
                sub_id,
                title,
                start_secs,
                end_secs,
                room,
                lecturer,
                status,
                ..
            }) = record.local_payload.clone()
            else {
                return Err(super::invalid_arg(
                    "请使用 recording_list 返回的录播课节引用",
                ));
            };
            if record.kind != RefKind::Object("recording".into()) {
                return Err(super::invalid_arg(
                    "请使用 recording_list 返回的录播课节引用",
                ));
            }
            if status != "Replay" {
                let reason = non_replay_reason(status);
                return ToolProjection::new(ToolOutput::ok(json!({
                    "status": status,
                    "message": format!("该课节{reason}，暂无可导出的录播笔记与逐字稿")
                })));
            }

            let placeholder = format!("recording_notes.{}", notes_extension(options.format));
            let cached = call.context.allocate_workspace_file(&placeholder)?;
            let query = RecordingQuery::ExportNotes {
                course_id,
                sub_id,
                options: RecordingNotesExportOptions {
                    metadata: ClassroomNotesMetadata {
                        course_title,
                        session_title: title,
                        start_secs: (start_secs > 0).then_some(start_secs),
                        end_secs: (end_secs > 0).then_some(end_secs),
                        room: (!room.trim().is_empty()).then_some(room),
                        lecturer: (!lecturer.trim().is_empty()).then_some(lecturer),
                    },
                    options,
                    dest_path: cached.path.clone(),
                },
            };
            let CampusFacts::Recording(RecordingFacts::ExportedNotes(exported)) = call
                .context
                .campus_facts(ReadQuery::Recording(query))
                .await?
            else {
                return Err(ToolError::unavailable());
            };

            let file_name = recording_notes_filename(
                input.suggested_name.as_deref(),
                &exported.suggested_filename,
                exported.format,
            );
            let (file_record, workspace_file) = call.context.register_generated_file(
                cached,
                file_name.clone(),
                exported.byte_len,
                "SPOC 录播笔记",
            )?;
            let delivery = call
                .context
                .deliver(workspace_file, Some(file_name.clone()))?;

            let (included_sections, missing_sections) = split_notes_sections(options, &exported);

            let mut projection = ToolProjection::new(ToolOutput::ok(json!({
                "ref": file_record.ref_id,
                "name": file_name,
                "source": "SPOC 录播笔记",
                "format": notes_format_label(exported.format),
                "byte_len": exported.byte_len,
                "included_sections": included_sections,
                "missing_sections": missing_sections,
                "chapter_count": exported.chapter_count,
                "qa_count": exported.qa_count,
                "transcript_segments": exported.transcript_segments,
                "presented": 1
            })))?;
            projection
                .ui_cards
                .push(UiCard::FileDelivery(FileDeliveryCard {
                    items: vec![delivery],
                }));
            Ok(projection)
        })
    }
}

fn split_notes_sections(
    options: ClassroomNotesExportOptions,
    exported: &ubaa_tools::backend::ExportedRecordingNotes,
) -> (Vec<&'static str>, Vec<&'static str>) {
    let mut included = Vec::new();
    let mut missing = Vec::new();
    for (requested, actual, label) in [
        (
            options.include_summary,
            exported.included_summary,
            "summary",
        ),
        (
            options.include_chapters,
            exported.included_chapters,
            "chapters",
        ),
        (
            options.include_transcript,
            exported.included_transcript,
            "transcript",
        ),
    ] {
        if requested {
            if actual {
                included.push(label);
            } else {
                missing.push(label);
            }
        }
    }
    (included, missing)
}

fn list(
    kcid: &str,
    catalog: ubaa_core::facade::ClassroomCatalog,
    number: Option<NonZeroU32>,
    limit: Option<NonZeroU32>,
) -> Result<ToolProjection, ToolError> {
    let mut rows = Vec::new();
    for session in catalog.sessions {
        let status = match session.status {
            ClassroomStatus::Live => "Live",
            ClassroomStatus::Upcoming => "Upcoming",
            ClassroomStatus::Replay => "Replay",
            ClassroomStatus::NoReplay => "NoReplay",
            ClassroomStatus::Other { .. } => "Other",
        };
        let title: String = session.title.chars().take(96).collect();
        let local = LocalObject::RecordingSession {
            kcid: kcid.into(),
            course_id: catalog.course_id.clone(),
            course_title: catalog.title.chars().take(96).collect(),
            sub_id: session.sub_id.clone(),
            title: title.clone(),
            start_secs: session.start_secs,
            end_secs: session.end_secs,
            room: session.room.clone(),
            lecturer: session.lecturer.clone(),
            status,
        };
        let record = RefRecord::new(
            RefKind::Object("recording".into()),
            json!([kcid, catalog.course_id, session.sub_id]).to_string(),
            OpaqueLocal::Object(local),
        );
        let item = json!({
            "ref":record.ref_id, "title":UntrustedContent::new(title),
            "kind":"session","status":status,"room":UntrustedContent::new(session.room),"lecturer":UntrustedContent::new(session.lecturer),
            "week":session.week, "start_secs":session.start_secs,"end_secs":session.end_secs
        });
        rows.push((item, Some(record)));
    }
    let mut result = page(rows, number, limit, vec![])?;
    let cards = result
        .model_view
        .data
        .iter()
        .filter_map(|data| data["items"].as_array())
        .flatten()
        .zip(&result.local_refs)
        .filter_map(|(item, record)| {
            let OpaqueLocal::Object(LocalObject::RecordingSession { sub_id, .. }) =
                &record.local_payload
            else {
                return None;
            };
            Some(HistoryRow {
                title: item["title"]["text"].as_str()?.into(),
                badge: item["status"].as_str().map(str::to_owned),
                recording: (item["status"] == "Replay").then_some(RecordingPoint {
                    kcid: kcid.into(),
                    course_id: catalog.course_id.clone(),
                    sub_id: sub_id.clone(),
                    seconds: 0,
                }),
                ..HistoryRow::default()
            })
        })
        .collect();
    result.read_card(HistoryCardKind::Recording, cards);
    Ok(result)
}

#[derive(Default)]
struct Evidence {
    kcid: String,
    items: Vec<Value>,
    rows: Vec<HistoryRow>,
    partial: bool,
}

impl Evidence {
    fn summary(&mut self, recording: &Recording, summary: ubaa_core::facade::ClassSummary) {
        if let Some(text) = summary.summary {
            self.add(recording, "摘要", &text, None);
        }
        if !summary.keywords.is_empty() {
            self.add(recording, "关键词", &summary.keywords.join("、"), None);
        }
        for chapter in summary.chapters {
            self.add(
                recording,
                "章节",
                &format!("{}：{}", chapter.headline, chapter.summary),
                Some(chapter.start_ms),
            );
        }
        for pair in summary.qa {
            self.add(
                recording,
                "问答",
                &format!("{}：{}", pair.question, pair.answer),
                Some(pair.start_ms),
            );
        }
    }

    fn add(&mut self, recording: &Recording, kind: &str, text: &str, ms: Option<i64>) {
        if text.trim().is_empty() {
            self.partial = true;
            return;
        }
        let seconds = ms.and_then(|time| u32::try_from(time / 1000).ok());
        let excerpt = clean(text, recording);
        self.rows.push(HistoryRow {
            title: kind.into(),
            subtitle: Some(excerpt.chars().take(96).collect()),
            recording: seconds.map(|seconds| RecordingPoint {
                kcid: self.kcid.clone(),
                course_id: recording.course_id.clone(),
                sub_id: recording.sub_id.clone(),
                seconds,
            }),
            ..HistoryRow::default()
        });
        self.items
            .push(json!({"kind":kind,"seconds":seconds,"begin_ms":ms,"content":UntrustedContent::new(excerpt)}));
    }

    fn finish(self) -> Result<ToolProjection, ToolError> {
        let mut output = ToolOutput::ok(json!({"items":self.items}));
        let mut info = coverage(self.items.is_empty(), vec![], false, false);
        if self.partial {
            info.state = super::CoverageState::Partial;
            info.truncated = true;
        }
        output.coverage = Some(info);
        let mut result = ToolProjection::new(output)?;
        result.read_card(HistoryCardKind::Recording, self.rows);
        Ok(result)
    }
}
