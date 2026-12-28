use super::{Context, OpError, Output};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{fs, path::PathBuf};
use ubaa_core::facade::{
    ClassChapter, ClassQuestion, ClassSlide, ClassroomNotesExportOptions, ClassroomNotesFormat,
    ClassroomNotesMetadata, ClassroomSession, ClassroomSlideExportPlan, ClassroomStatus,
    PlaybackKind, TranscriptSegment, UbaaClient,
};

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct CatalogInput {
    /// 取 `spoc_courses` 的 `course_id`。
    kcid: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
enum Status {
    Live,
    Replay,
    NoReplay,
    Upcoming,
    Other {
        sub_status: String,
        playback_status: String,
    },
}

impl From<ClassroomStatus> for Status {
    fn from(value: ClassroomStatus) -> Self {
        match value {
            ClassroomStatus::Live => Self::Live,
            ClassroomStatus::Replay => Self::Replay,
            ClassroomStatus::NoReplay => Self::NoReplay,
            ClassroomStatus::Upcoming => Self::Upcoming,
            ClassroomStatus::Other {
                sub_status,
                playback_status,
            } => Self::Other {
                sub_status,
                playback_status,
            },
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct Period {
    sub_id: String,
    title: String,
    week: Option<u32>,
    start_secs: i64,
    end_secs: i64,
    room: String,
    lecturer: String,
    status: Status,
    tencent_meeting: bool,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Catalog {
    course_id: String,
    title: String,
    teachers: Vec<String>,
    term_name: String,
    sessions: Vec<Period>,
}

pub(super) async fn catalog(ctx: Context, input: CatalogInput) -> Output<Catalog> {
    let kcid = input.kcid.as_str();
    let result = ctx
        .run_routed_read(
            |client| async move { Box::pin(client.spoc_classroom_catalog(kcid)).await },
        )
        .await?;
    Ok(result.map(|catalog| Catalog {
        course_id: catalog.course_id,
        title: catalog.title,
        teachers: catalog.teachers,
        term_name: catalog.term_name,
        sessions: catalog
            .sessions
            .into_iter()
            .map(|p| Period {
                sub_id: p.sub_id,
                title: p.title,
                week: p.week,
                start_secs: p.start_secs,
                end_secs: p.end_secs,
                room: p.room,
                lecturer: p.lecturer,
                status: p.status.into(),
                tencent_meeting: p.tencent_meeting,
            })
            .collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct SessionInput {
    /// 取 `recording_catalog` 返回的录播 `course_id`。
    course_id: String,
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
enum SourceKind {
    Teacher,
    Slides,
    Student,
}

#[derive(Serialize, JsonSchema)]
struct Source {
    kind: SourceKind,
    url: String,
    duration_secs: Option<i64>,
    time_offset_secs: Option<i64>,
    resource_guid: Option<String>,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Session {
    title: String,
    start_secs: i64,
    end_secs: i64,
    status: Status,
    sources: Vec<Source>,
}

pub(super) async fn session(ctx: Context, input: SessionInput) -> Output<Session> {
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.spoc_classroom_session(&input.course_id, &input.sub_id)).await
        })
        .await?;
    Ok(result.map(|session| Session {
        title: session.title,
        start_secs: session.start_secs,
        end_secs: session.end_secs,
        status: session.status.into(),
        sources: session
            .sources
            .into_iter()
            .map(|source| Source {
                kind: match source.kind {
                    PlaybackKind::Teacher => SourceKind::Teacher,
                    PlaybackKind::Slides => SourceKind::Slides,
                    PlaybackKind::Student => SourceKind::Student,
                },
                url: source.url,
                duration_secs: source.duration_secs,
                time_offset_secs: source.time_offset_secs,
                resource_guid: source.resource_guid,
            })
            .collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct SummaryInput {
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
    /// 取该课节 `recording_session` 的 `sources[].resource_guid`。
    resource_guid: String,
}

#[derive(Serialize, JsonSchema)]
struct QuestionOutput {
    question: String,
    answer: String,
    start_ms: i64,
}

impl From<ClassQuestion> for QuestionOutput {
    fn from(value: ClassQuestion) -> Self {
        Self {
            question: value.question,
            answer: value.answer,
            start_ms: value.start_ms,
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct Chapter {
    start_ms: i64,
    end_ms: i64,
    headline: String,
    summary: String,
}

impl From<ClassChapter> for Chapter {
    fn from(value: ClassChapter) -> Self {
        Self {
            start_ms: value.start_ms,
            end_ms: value.end_ms,
            headline: value.headline,
            summary: value.summary,
        }
    }
}

#[derive(Serialize, JsonSchema)]
pub(super) struct SummaryOutput {
    summary: Option<String>,
    keywords: Vec<String>,
    qa: Vec<QuestionOutput>,
    chapters: Vec<Chapter>,
}

pub(super) async fn summary(ctx: Context, input: SummaryInput) -> Output<SummaryOutput> {
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.spoc_classroom_summary(&input.sub_id, &input.resource_guid)).await
        })
        .await?;
    Ok(result.map(|s| SummaryOutput {
        summary: s.summary,
        keywords: s.keywords,
        qa: s.qa.into_iter().map(Into::into).collect(),
        chapters: s.chapters.into_iter().map(Into::into).collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct TranscriptInput {
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
    /// 取该课节 `recording_session` 的 `sources[].resource_guid`。
    resource_guid: String,
    /// 仅保留匹配的逐字稿片段。
    keyword: Option<String>,
}

#[derive(Serialize, JsonSchema)]
struct Segment {
    begin_ms: i64,
    end_ms: i64,
    text: String,
}

impl From<TranscriptSegment> for Segment {
    fn from(value: TranscriptSegment) -> Self {
        Self {
            begin_ms: value.begin_ms,
            end_ms: value.end_ms,
            text: value.text,
        }
    }
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Transcript {
    segments: Vec<Segment>,
}

pub(super) async fn transcript(ctx: Context, input: TranscriptInput) -> Output<Transcript> {
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.spoc_classroom_transcript(&input.sub_id, &input.resource_guid)).await
        })
        .await?;
    let keyword = input
        .keyword
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_lowercase);
    Ok(result.map(|t| Transcript {
        segments: t
            .segments
            .into_iter()
            .filter(|s| {
                keyword
                    .as_ref()
                    .is_none_or(|key| s.text.to_lowercase().contains(key))
            })
            .map(Into::into)
            .collect(),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct SlidesInput {
    /// 取 `recording_catalog` 返回的录播 `course_id`。
    course_id: String,
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
    /// 取该课节 `recording_session` 的 `sources[].resource_guid`。
    resource_guid: String,
}

#[derive(Serialize, JsonSchema)]
struct Slide {
    offset_ms: i64,
    image_url: String,
    thumb_url: String,
}

impl From<ClassSlide> for Slide {
    fn from(value: ClassSlide) -> Self {
        Self {
            offset_ms: value.offset_ms,
            image_url: value.image_url,
            thumb_url: value.thumb_url,
        }
    }
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Timeline {
    slides: Vec<Slide>,
}

pub(super) async fn slides(ctx: Context, input: SlidesInput) -> Output<Timeline> {
    let input = &input;
    let result = ctx
        .run_routed_read(|client| async move {
            Box::pin(client.spoc_classroom_slides(
                &input.course_id,
                &input.sub_id,
                &input.resource_guid,
            ))
            .await
        })
        .await?;
    Ok(result.map(|t| Timeline {
        slides: t.slides.into_iter().map(Into::into).collect(),
    }))
}

fn teacher_guid(session: &ClassroomSession) -> Result<&str, OpError> {
    session
        .sources
        .iter()
        .find(|s| s.kind == PlaybackKind::Teacher)
        .and_then(|s| s.resource_guid.as_deref())
        .filter(|guid| !guid.is_empty())
        .ok_or_else(|| OpError::invalid("该课节没有可用的教师录播资源标识"))
}

#[derive(Deserialize, JsonSchema)]
#[serde(rename_all = "lowercase", deny_unknown_fields)]
enum Format {
    Markdown,
    Txt,
    Srt,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct NotesInput {
    /// 笔记展示的课程名称。
    course_name: Option<String>,
    /// 笔记展示的教室。
    classroom: Option<String>,
    /// 笔记展示的教师。
    teacher: Option<String>,
    /// 取 `recording_catalog` 返回的录播 `course_id`。
    course_id: String,
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
    /// 取课节播放源的 `resource_guid`，省略时查找教师录播。
    resource_guid: Option<String>,
    /// 笔记选 `markdown` 或 `txt`，字幕选 `srt`。
    format: Format,
    /// 包含课堂总结，笔记默认开启。
    include_summary: Option<bool>,
    /// 包含章节，笔记默认开启。
    include_chapters: Option<bool>,
    /// 包含逐字稿，默认开启。
    include_transcript: Option<bool>,
    /// 保留时间戳，默认开启。
    include_timestamps: Option<bool>,
    /// 写入并覆盖本机文件，省略直接返回文本。
    output_path: Option<PathBuf>,
}

impl NotesInput {
    fn options(&self) -> ClassroomNotesExportOptions {
        let format = match self.format {
            Format::Markdown => ClassroomNotesFormat::Markdown,
            Format::Txt => ClassroomNotesFormat::Text,
            Format::Srt => ClassroomNotesFormat::Srt,
        };
        let notes = format != ClassroomNotesFormat::Srt;
        ClassroomNotesExportOptions {
            format,
            include_summary: self.include_summary.unwrap_or(notes),
            include_chapters: self.include_chapters.unwrap_or(notes),
            include_transcript: self.include_transcript.unwrap_or(true),
            include_timestamps: self.include_timestamps.unwrap_or(true),
        }
    }
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Notes {
    output_path: Option<PathBuf>,
    content: Option<String>,
    suggested_filename: String,
    byte_len: usize,
    included_summary: bool,
    included_chapters: bool,
    included_transcript: bool,
    chapter_count: u32,
    qa_count: u32,
    transcript_segments: u32,
}

pub(super) async fn export_notes(ctx: Context, input: NotesInput) -> Output<Notes> {
    let options = input.options();
    let bound = ctx.bind_online(Binding::Read).await?;
    let client = &bound.client;
    let session = Box::pin(client.spoc_classroom_session(&input.course_id, &input.sub_id)).await?;
    let guid = match input.resource_guid.as_deref() {
        Some(value) => value,
        None => teacher_guid(&session.data)?,
    };
    let summary = if options.include_summary || options.include_chapters {
        Some(
            Box::pin(client.spoc_classroom_summary(&input.sub_id, guid))
                .await?
                .data,
        )
    } else {
        None
    };
    let transcript = if options.include_transcript {
        Some(
            Box::pin(client.spoc_classroom_transcript(&input.sub_id, guid))
                .await?
                .data,
        )
    } else {
        None
    };
    let metadata = ClassroomNotesMetadata {
        session_title: session.data.title,
        start_secs: Some(session.data.start_secs),
        end_secs: Some(session.data.end_secs),
        course_title: input.course_name.unwrap_or_default(),
        room: input.classroom,
        lecturer: input.teacher,
    };
    let formatted = UbaaClient::format_classroom_notes(
        &metadata,
        summary.as_ref(),
        transcript.as_ref(),
        options,
    )?;
    let byte_len = formatted.content.len();
    let content = if let Some(path) = input.output_path.as_ref() {
        fs::write(path, formatted.content)
            .map_err(|_| OpError::internal("无法写入课堂笔记文件"))?;
        None
    } else {
        Some(formatted.content)
    };
    Ok(ubaa_core::facade::Routed {
        resolution: session.resolution,
        data: Notes {
            output_path: input.output_path,
            content,
            suggested_filename: formatted.suggested_filename,
            byte_len,
            included_summary: formatted.included_summary,
            included_chapters: formatted.included_chapters,
            included_transcript: formatted.included_transcript,
            chapter_count: formatted.chapter_count,
            qa_count: formatted.qa_count,
            transcript_segments: formatted.transcript_segments,
        },
    }
    .into())
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct ExportSlides {
    /// 取 `recording_catalog` 返回的录播 `course_id`。
    course_id: String,
    /// 取录播目录 `sessions[].sub_id`。
    sub_id: String,
    /// 取课节播放源的 `resource_guid`，省略时查找教师录播。
    resource_guid: Option<String>,
    /// 本机 PDF 文件路径。
    output_path: PathBuf,
    /// 过滤签到页。
    exclude_signin: Option<bool>,
    /// 过滤暗色空白页。
    exclude_dark_blank: Option<bool>,
    /// 合并重复页。
    fold_duplicates: Option<bool>,
    /// 从 1 开始，按给定顺序导出。整套导出默认启用三项过滤，指定页码时只应用显式开启的过滤。
    pages: Option<Vec<u32>>,
}

struct WorkDir(PathBuf);

impl WorkDir {
    fn new() -> Result<Self, OpError> {
        let path = std::env::temp_dir().join(format!("ubaa-slides-{}", uuid::Uuid::new_v4()));
        let builder = &mut fs::DirBuilder::new();
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(builder, 0o700);
        builder
            .create(&path)
            .map_err(|_| OpError::internal("无法创建幻灯片临时目录"))?;
        Ok(Self(path))
    }
}

impl Drop for WorkDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

#[derive(Serialize, JsonSchema, Default)]
struct SlideStats {
    total_slides: usize,
    selected_pages: usize,
    failed_downloads: u32,
    skipped_signin: usize,
    skipped_dark_blank: usize,
    skipped_duplicate: usize,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct SlideReceipt {
    output_path: PathBuf,
    page_count: u32,
    byte_len: i64,
    stats: SlideStats,
}

fn slide_urls(slides: Vec<ClassSlide>, pages: Option<&[u32]>) -> Result<Vec<String>, OpError> {
    if slides.is_empty() {
        return Err(OpError::invalid("该课节没有可导出的幻灯片"));
    }
    let Some(pages) = pages else {
        return Ok(slides.into_iter().map(|slide| slide.image_url).collect());
    };
    if pages.is_empty() {
        return Err(OpError::invalid("请至少选择一页幻灯片"));
    }
    pages
        .iter()
        .map(|page| {
            page.checked_sub(1)
                .and_then(|i| slides.get(i as usize))
                .map(|slide| slide.image_url.clone())
                .ok_or_else(|| OpError::invalid(&format!("页码须在 1 到 {} 之间", slides.len())))
        })
        .collect()
}

fn filter_slides(
    input: &ExportSlides,
    plan: ClassroomSlideExportPlan,
    total: usize,
) -> Result<(Vec<PathBuf>, SlideStats), OpError> {
    let mut paths = Vec::new();
    let mut stats = SlideStats {
        total_slides: total,
        selected_pages: plan.items.len(),
        failed_downloads: plan.failed_count,
        ..Default::default()
    };
    let default_filter = input.pages.is_none();
    for item in plan.items {
        let Some(path) = item.local_path else {
            continue;
        };
        if input.exclude_signin.unwrap_or(default_filter) && item.is_iclass_signin {
            stats.skipped_signin += 1;
        } else if input.exclude_dark_blank.unwrap_or(default_filter) && item.is_dark_blank {
            stats.skipped_dark_blank += 1;
        } else if input.fold_duplicates.unwrap_or(default_filter) && item.duplicate_of_next {
            stats.skipped_duplicate += 1;
        } else {
            paths.push(PathBuf::from(path));
        }
    }
    if paths.is_empty() {
        return Err(OpError::invalid("筛选后没有可导出的幻灯片，请调整筛选条件"));
    }
    Ok((paths, stats))
}

pub(super) async fn export_slides(ctx: Context, input: ExportSlides) -> Output<SlideReceipt> {
    let bound = ctx.bind_online(Binding::Read).await?;
    let client = &bound.client;
    let session;
    let guid = if let Some(value) = input.resource_guid.as_deref() {
        value
    } else {
        session = Box::pin(client.spoc_classroom_session(&input.course_id, &input.sub_id))
            .await?
            .data;
        teacher_guid(&session)?
    };
    let timeline =
        Box::pin(client.spoc_classroom_slides(&input.course_id, &input.sub_id, guid)).await?;
    let total = timeline.data.slides.len();
    let urls = slide_urls(timeline.data.slides, input.pages.as_deref())?;
    let work = WorkDir::new()?;
    let plan = Box::pin(UbaaClient::prepare_classroom_slide_export(&urls, &work.0)).await?;
    let (paths, stats) = filter_slides(&input, plan, total)?;
    let receipt = Box::pin(UbaaClient::export_classroom_slides_pdf_with_progress(
        &paths,
        &input.output_path,
        None,
    ))
    .await?;
    Ok(ubaa_core::facade::Routed {
        resolution: timeline.resolution,
        data: SlideReceipt {
            output_path: input.output_path,
            page_count: receipt.page_count,
            byte_len: receipt.byte_len,
            stats,
        },
    }
    .into())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use ubaa_core::facade::{ClassroomSlideExportItem, Transcript};

    #[test]
    fn 选页保留给定顺序并拒绝越界页码() {
        let slides = || {
            ["a", "b"]
                .map(|name| ClassSlide {
                    image_url: name.into(),
                    thumb_url: String::new(),
                    offset_ms: 0,
                })
                .into()
        };
        assert_eq!(slide_urls(slides(), Some(&[2, 1])).unwrap(), ["b", "a"]);
        for pages in [&[][..], &[0], &[1, 3]] {
            assert!(slide_urls(slides(), Some(pages)).is_err());
        }
    }

    #[test]
    fn 整套导出按优先级过滤并清理临时文件() {
        let input: ExportSlides = serde_json::from_value(
            json!({"course_id":"c","sub_id":"s","output_path":"slides.pdf"}),
        )
        .unwrap();
        let work = WorkDir::new().unwrap();
        let path = work.0.join("sample");
        fs::write(&path, b"fixture").unwrap();
        let page = ClassroomSlideExportItem {
            local_path: Some(path.to_string_lossy().into_owned()),
            ..Default::default()
        };
        let plan = ClassroomSlideExportPlan {
            items: vec![
                ClassroomSlideExportItem {
                    is_iclass_signin: true,
                    is_dark_blank: true,
                    ..page.clone()
                },
                ClassroomSlideExportItem {
                    is_dark_blank: true,
                    ..page.clone()
                },
                ClassroomSlideExportItem {
                    duplicate_of_next: true,
                    ..page.clone()
                },
                ClassroomSlideExportItem::default(),
                page,
            ],
            failed_count: 1,
        };
        let (paths, stats) = filter_slides(&input, plan, 5).unwrap();
        assert_eq!(paths, std::slice::from_ref(&path));
        assert_eq!(
            (
                stats.skipped_signin,
                stats.skipped_dark_blank,
                stats.skipped_duplicate,
                stats.failed_downloads
            ),
            (1, 1, 1, 1)
        );
        drop(work);
        assert!(!path.exists());
    }

    #[test]
    fn 默认字幕选项能直接格式化逐字稿() {
        let input: NotesInput =
            serde_json::from_value(json!({"course_id":"c","sub_id":"s","format":"srt"})).unwrap();
        let transcript = Transcript {
            segments: vec![TranscriptSegment {
                begin_ms: 0,
                end_ms: 1500,
                text: "导数".into(),
            }],
        };
        let notes = UbaaClient::format_classroom_notes(
            &ClassroomNotesMetadata::default(),
            None,
            Some(&transcript),
            input.options(),
        )
        .unwrap();
        assert!(notes.content.contains("00:00:01,500"));
        assert!(notes.content.contains("导数"));
    }
}
