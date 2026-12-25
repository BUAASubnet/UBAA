use super::{CampusClient, ReadError, ReadResult};
use ubaa_core::facade::{
    ClassSummary, ClassroomCatalog, ClassroomNotesExportOptions, ClassroomNotesFormat,
    ClassroomNotesMetadata, ClassroomStatus, ErrorCode, PlaybackKind, Transcript,
};

pub struct RecordingNotesExportOptions {
    pub metadata: ClassroomNotesMetadata,
    pub options: ClassroomNotesExportOptions,
    pub dest_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExportedRecordingNotes {
    pub format: ClassroomNotesFormat,
    pub suggested_filename: String,
    pub included_summary: bool,
    pub included_chapters: bool,
    pub included_transcript: bool,
    pub chapter_count: u32,
    pub qa_count: u32,
    pub transcript_segments: u32,
    pub byte_len: u64,
}

#[allow(clippy::struct_excessive_bools)]
pub struct RecordingSlideExportOptions {
    pub exclude_signin: bool,
    pub exclude_dark_blank: bool,
    pub fold_duplicates: bool,
    pub exclude_other_qr: bool,
    pub pages: Option<Vec<u32>>,
    pub dest_path: PathBuf,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExportedRecordingSlides {
    pub total_slides: usize,
    pub exported_pages: usize,
    pub skipped_signin: usize,
    pub skipped_dark_blank: usize,
    pub skipped_duplicate: usize,
    pub skipped_other_qr: usize,
    pub failed_downloads: usize,
    pub byte_len: u64,
}

pub enum RecordingQuery {
    Catalog(String),
    Summary {
        course_id: String,
        sub_id: String,
    },
    Overview {
        course_id: String,
        sub_id: String,
    },
    Slides {
        course_id: String,
        sub_id: String,
        pages: Option<Vec<u32>>,
    },
    ExportSlides {
        course_id: String,
        sub_id: String,
        options: RecordingSlideExportOptions,
    },
    ExportNotes {
        course_id: String,
        sub_id: String,
        options: RecordingNotesExportOptions,
    },
    Transcript {
        course_id: String,
        sub_id: String,
    },
}

pub enum RecordingFacts {
    Catalog(ClassroomCatalog),
    Summary(String, ClassSummary),
    Overview(String, Option<ClassSummary>, Option<usize>),
    Slides(String, usize, Vec<SlidePage>),
    ExportedSlides(ExportedRecordingSlides),
    ExportedNotes(ExportedRecordingNotes),
    Transcript(String, Transcript),
}

impl CampusClient {
    pub(super) async fn recording(&self, query: RecordingQuery) -> ReadResult<RecordingFacts> {
        let (course_id, sub_id) = match &query {
            RecordingQuery::Catalog(course) => {
                let mut catalog = self.client.spoc_classroom_catalog(course).await?.data;
                catalog
                    .sessions
                    .retain(|session| !session.sub_id.is_empty() && !session.tencent_meeting);
                return Ok(RecordingFacts::Catalog(catalog));
            }
            RecordingQuery::Summary { course_id, sub_id }
            | RecordingQuery::Overview { course_id, sub_id }
            | RecordingQuery::Slides {
                course_id, sub_id, ..
            }
            | RecordingQuery::ExportSlides {
                course_id, sub_id, ..
            }
            | RecordingQuery::ExportNotes {
                course_id, sub_id, ..
            }
            | RecordingQuery::Transcript { course_id, sub_id } => {
                (course_id.as_str(), sub_id.as_str())
            }
        };
        let session = self
            .client
            .spoc_classroom_session(course_id, sub_id)
            .await?
            .data;
        if session.status != ClassroomStatus::Replay {
            return Err(ReadError::Stale);
        }
        let guid = session
            .sources
            .iter()
            .find(|source| source.kind == PlaybackKind::Teacher)
            .and_then(|source| source.resource_guid.as_deref())
            .filter(|value| !value.is_empty())
            .ok_or(ReadError::Unavailable)?
            .to_owned();
        match &query {
            RecordingQuery::Catalog(_) => unreachable!(),
            RecordingQuery::Slides { pages, .. } => {
                self.recording_slides(course_id, sub_id, guid, pages.as_deref())
                    .await
            }
            RecordingQuery::ExportSlides { options, .. } => {
                self.recording_export_slides(course_id, sub_id, &guid, options)
                    .await
            }
            RecordingQuery::ExportNotes { options, .. } => {
                let exported = self.export_notes(sub_id, &guid, &session, options).await?;
                Ok(RecordingFacts::ExportedNotes(exported))
            }
            RecordingQuery::Overview { .. } => {
                let (summary, slides) = futures_util::future::join(
                    self.client.spoc_classroom_summary(sub_id, &guid),
                    self.client.spoc_classroom_slides(course_id, sub_id, &guid),
                )
                .await;
                overview(
                    guid,
                    summary.map(|value| value.data).map_err(Into::into),
                    slides
                        .map(|value| value.data.slides.len())
                        .map_err(Into::into),
                )
            }
            RecordingQuery::Summary { .. } => {
                let data = self
                    .client
                    .spoc_classroom_summary(sub_id, &guid)
                    .await?
                    .data;
                Ok(RecordingFacts::Summary(guid, data))
            }
            RecordingQuery::Transcript { .. } => {
                let data = self
                    .client
                    .spoc_classroom_transcript(sub_id, &guid)
                    .await?
                    .data;
                Ok(RecordingFacts::Transcript(guid, data))
            }
        }
    }

    async fn recording_slides(
        &self,
        course_id: &str,
        sub_id: &str,
        guid: String,
        pages: Option<&[u32]>,
    ) -> ReadResult<RecordingFacts> {
        let timeline = self
            .client
            .spoc_classroom_slides(course_id, sub_id, &guid)
            .await?
            .data;
        let total = timeline.slides.len();
        let rows = if let Some(pages) = pages {
            images(&timeline.slides, pages).await?
        } else {
            let summary = self
                .client
                .spoc_classroom_summary(sub_id, &guid)
                .await
                .map_or_else(|_| ClassSummary::default(), |value| value.data);
            timeline_rows(&timeline.slides, &summary)
        };
        Ok(RecordingFacts::Slides(guid, total, rows))
    }

    async fn recording_export_slides(
        &self,
        course_id: &str,
        sub_id: &str,
        guid: &str,
        options: &RecordingSlideExportOptions,
    ) -> ReadResult<RecordingFacts> {
        let timeline = self
            .client
            .spoc_classroom_slides(course_id, sub_id, guid)
            .await?
            .data;
        if timeline.slides.is_empty() {
            return Err(ReadError::Business(
                "该录播课节没有可导出的课堂幻灯片".into(),
            ));
        }
        let exported = export_slides_pdf(&timeline.slides, options).await?;
        Ok(RecordingFacts::ExportedSlides(exported))
    }
}

fn overview(
    guid: String,
    summary: ReadResult<ClassSummary>,
    slides: ReadResult<usize>,
) -> ReadResult<RecordingFacts> {
    match (summary, slides) {
        (Err(error), Err(_)) => Err(error),
        (summary, slides) => Ok(RecordingFacts::Overview(guid, summary.ok(), slides.ok())),
    }
}
#[test]
fn 摘要与课件数量可独立返回() {
    let summary = ClassSummary {
        summary: Some("导数".into()),
        ..ClassSummary::default()
    };
    let result = overview(String::new(), Ok(summary), Err(ReadError::Unavailable)).unwrap();
    let RecordingFacts::Overview(_, Some(summary), None) = result else {
        panic!()
    };
    assert_eq!(summary.summary.as_deref(), Some("导数"));
    assert!(matches!(
        overview(String::new(), Err(ReadError::Unavailable), Ok(0)),
        Ok(RecordingFacts::Overview(_, None, Some(0)))
    ));
}
use std::{fs, path::PathBuf};
use ubaa_core::facade::{ClassSlide, ClassroomSlideExportItem, UbaaClient};
pub struct SlidePage {
    pub page: u32,
    pub seconds: i64,
    pub chapter: Option<String>,
    pub content: SlideContent,
}
pub enum SlideContent {
    Timeline,
    Skipped(&'static str),
    Image(Vec<u8>, &'static str),
}
fn timeline_rows(slides: &[ClassSlide], summary: &ClassSummary) -> Vec<SlidePage> {
    slides
        .iter()
        .enumerate()
        .map(|(index, slide)| SlidePage {
            page: u32::try_from(index + 1).unwrap_or(u32::MAX),
            seconds: slide.offset_ms / 1000,
            chapter: summary
                .chapters
                .iter()
                .find(|chapter| (chapter.start_ms..chapter.end_ms).contains(&slide.offset_ms))
                .map(|chapter| chapter.headline.clone()),
            content: SlideContent::Timeline,
        })
        .collect()
}
struct WorkDir(PathBuf);
#[test]
fn 临时图片在退出时删除且签到黑屏优先跳过() {
    let dir = WorkDir::new().unwrap();
    let path = dir.0.join("slide.jpg");
    fs::write(&path, [255, 216, 255]).unwrap();
    let mut item = ClassroomSlideExportItem {
        index: 0,
        local_path: Some(path.to_string_lossy().into_owned()),
        width: 1,
        height: 1,
        byte_len: 3,
        is_iclass_signin: true,
        has_other_qr: false,
        is_dark_blank: true,
        duplicate_of_next: false,
    };
    assert!(matches!(
        content(&item),
        SlideContent::Skipped("课堂签到码页，已跳过")
    ));
    item.is_iclass_signin = false;
    assert!(matches!(
        content(&item),
        SlideContent::Skipped("黑屏或空白页，已跳过")
    ));
    item.is_dark_blank = false;
    assert!(matches!(
        content(&item),
        SlideContent::Image(_, "image/jpeg")
    ));
    drop(dir);
    assert!(!path.parent().unwrap().exists());
}
impl WorkDir {
    fn new() -> ReadResult<Self> {
        let path = std::env::temp_dir().join(format!("ubaa-slides-{}", uuid::Uuid::new_v4()));
        let builder = fs::DirBuilder::new();
        #[cfg(unix)]
        let mut builder = builder;
        #[cfg(unix)]
        std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
        builder.create(&path).map_err(|_| ReadError::Unavailable)?;
        Ok(Self(path))
    }
}
impl Drop for WorkDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
fn content(item: &ClassroomSlideExportItem) -> SlideContent {
    if item.is_iclass_signin {
        return SlideContent::Skipped("课堂签到码页，已跳过");
    }
    if item.is_dark_blank {
        return SlideContent::Skipped("黑屏或空白页，已跳过");
    }
    let Some(bytes) = item
        .local_path
        .as_ref()
        .and_then(|path| fs::read(path).ok())
    else {
        return SlideContent::Skipped("图片下载失败");
    };
    if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        SlideContent::Image(bytes, "image/png")
    } else if bytes.starts_with(&[255, 216, 255]) {
        SlideContent::Image(bytes, "image/jpeg")
    } else {
        SlideContent::Skipped("图片格式不支持")
    }
}
fn image_urls(slides: &[ClassSlide], pages: &[u32]) -> ReadResult<Vec<String>> {
    if !(1..=3).contains(&pages.len())
        || pages
            .iter()
            .any(|&page| page == 0 || page as usize > slides.len())
    {
        return Err(ReadError::Business(format!(
            "共 {} 页，请从第 1 页开始，每次选 1 至 3 页分批读取",
            slides.len()
        )));
    }
    Ok(pages
        .iter()
        .map(|&page| slides[page as usize - 1].image_url.clone())
        .collect())
}
#[test]
fn 时间轴只投影章节时间并在下载前拒绝越界() {
    let slides = [ClassSlide {
        offset_ms: 30500,
        image_url: "original".into(),
        thumb_url: "thumb".into(),
    }];
    let summary = ClassSummary {
        chapters: vec![ubaa_core::facade::ClassChapter {
            start_ms: 30000,
            end_ms: 40000,
            headline: "导数".into(),
            summary: String::new(),
        }],
        ..ClassSummary::default()
    };
    let rows = timeline_rows(&slides, &summary);
    assert_eq!(
        (rows[0].page, rows[0].seconds, rows[0].chapter.as_deref()),
        (1, 30, Some("导数"))
    );
    assert!(matches!(rows[0].content, SlideContent::Timeline));
    assert!(image_urls(&slides, &[2]).is_err());
    assert_eq!(image_urls(&slides, &[1]).unwrap(), ["original"]);
}
async fn images(slides: &[ClassSlide], pages: &[u32]) -> ReadResult<Vec<SlidePage>> {
    let urls = image_urls(slides, pages)?;
    let dir = WorkDir::new()?;
    let export = UbaaClient::prepare_classroom_slide_export(&urls, &dir.0).await?;
    Ok(export
        .items
        .iter()
        .map(|item| {
            let page = pages[item.index as usize];
            SlidePage {
                page,
                seconds: slides[page as usize - 1].offset_ms / 1000,
                chapter: None,
                content: content(item),
            }
        })
        .collect())
}

async fn export_slides_pdf(
    slides: &[ClassSlide],
    options: &RecordingSlideExportOptions,
) -> ReadResult<ExportedRecordingSlides> {
    let total_slides = slides.len();
    let urls: Vec<String> = if let Some(pages) = &options.pages {
        if pages.is_empty()
            || pages
                .iter()
                .any(|&page| page == 0 || page as usize > total_slides)
        {
            return Err(ReadError::Business(format!(
                "共 {total_slides} 页，页码须在 1 至 {total_slides} 之间"
            )));
        }
        pages
            .iter()
            .map(|&page| slides[page as usize - 1].image_url.clone())
            .collect()
    } else {
        slides.iter().map(|slide| slide.image_url.clone()).collect()
    };
    let dir = WorkDir::new()?;
    let plan = UbaaClient::prepare_classroom_slide_export(&urls, &dir.0).await?;
    let mut selected = Vec::new();
    let mut skipped_signin = 0;
    let mut skipped_dark_blank = 0;
    let mut skipped_duplicate = 0;
    let mut skipped_other_qr = 0;
    let mut failed_downloads = 0;
    let explicit_pages = options.pages.is_some();
    for item in &plan.items {
        let Some(local_path) = item.local_path.as_ref() else {
            failed_downloads += 1;
            continue;
        };
        if !explicit_pages {
            if options.exclude_signin && item.is_iclass_signin {
                skipped_signin += 1;
                continue;
            }
            if options.exclude_dark_blank && item.is_dark_blank {
                skipped_dark_blank += 1;
                continue;
            }
            if options.fold_duplicates && item.duplicate_of_next {
                skipped_duplicate += 1;
                continue;
            }
            if options.exclude_other_qr && item.has_other_qr {
                skipped_other_qr += 1;
                continue;
            }
        }
        selected.push(PathBuf::from(local_path));
    }
    if selected.is_empty() {
        return Err(ReadError::Business(
            "筛选后没有可导出的录播 PPT 页面，可放宽过滤条件或指定页码后重试".into(),
        ));
    }
    let receipt =
        UbaaClient::export_classroom_slides_pdf_with_progress(&selected, &options.dest_path, None)
            .await?;
    Ok(ExportedRecordingSlides {
        total_slides,
        exported_pages: receipt.page_count as usize,
        skipped_signin,
        skipped_dark_blank,
        skipped_duplicate,
        skipped_other_qr,
        failed_downloads,
        byte_len: u64::try_from(receipt.byte_len).unwrap_or(0),
    })
}

impl CampusClient {
    async fn export_notes(
        &self,
        sub_id: &str,
        guid: &str,
        session: &ubaa_core::facade::ClassroomSession,
        request: &RecordingNotesExportOptions,
    ) -> ReadResult<ExportedRecordingNotes> {
        let mut metadata = request.metadata.clone();
        if metadata.session_title.trim().is_empty() {
            metadata.session_title.clone_from(&session.title);
        }
        if metadata.start_secs.is_none() {
            metadata.start_secs = Some(session.start_secs);
        }
        if metadata.end_secs.is_none() {
            metadata.end_secs = Some(session.end_secs);
        }
        let options = request.options;
        let dest_path = &request.dest_path;
        let want_summary = options.include_summary || options.include_chapters;
        let want_transcript =
            options.include_transcript || options.format == ClassroomNotesFormat::Srt;
        // Markdown / TXT 仅导出逐字稿时也顺带尝试读取章节用于分段，失败则静默降级为平铺。
        let fetch_summary = options.format != ClassroomNotesFormat::Srt;

        let (summary_result, transcript_result) = match (fetch_summary, want_transcript) {
            (true, true) => {
                let (summary, transcript) = futures_util::future::join(
                    self.client.spoc_classroom_summary(sub_id, guid),
                    self.client.spoc_classroom_transcript(sub_id, guid),
                )
                .await;
                (
                    Some(summary.map(|value| value.data).map_err(ReadError::from)),
                    Some(transcript.map(|value| value.data).map_err(ReadError::from)),
                )
            }
            (true, false) => (
                Some(
                    self.client
                        .spoc_classroom_summary(sub_id, guid)
                        .await
                        .map(|value| value.data)
                        .map_err(ReadError::from),
                ),
                None,
            ),
            (false, true) => (
                None,
                Some(
                    self.client
                        .spoc_classroom_transcript(sub_id, guid)
                        .await
                        .map(|value| value.data)
                        .map_err(ReadError::from),
                ),
            ),
            (false, false) => (None, None),
        };

        let (summary, transcript) = resolve_notes_sources(
            want_summary,
            want_transcript,
            summary_result,
            transcript_result,
        )?;
        let summary = summary.map(|data| scrub_summary(data, guid));
        let transcript = transcript.map(|data| scrub_transcript(data, guid));

        let formatted = UbaaClient::format_classroom_notes(
            &metadata,
            summary.as_ref(),
            transcript.as_ref(),
            options,
        )
        .map_err(|error| {
            if error.code == ErrorCode::InvalidInput {
                ReadError::Business(error.message)
            } else {
                ReadError::from(error)
            }
        })?;

        let bytes = formatted.content.as_bytes();
        fs::write(dest_path, bytes).map_err(|_| ReadError::Unavailable)?;

        Ok(ExportedRecordingNotes {
            format: options.format,
            suggested_filename: formatted.suggested_filename,
            included_summary: formatted.included_summary,
            included_chapters: formatted.included_chapters,
            included_transcript: formatted.included_transcript,
            chapter_count: formatted.chapter_count,
            qa_count: formatted.qa_count,
            transcript_segments: formatted.transcript_segments,
            byte_len: bytes.len() as u64,
        })
    }
}

fn resolve_notes_sources(
    want_summary: bool,
    want_transcript: bool,
    summary: Option<ReadResult<ClassSummary>>,
    transcript: Option<ReadResult<Transcript>>,
) -> ReadResult<(Option<ClassSummary>, Option<Transcript>)> {
    if want_summary
        && let Some(Err(error @ (ReadError::AuthRequired | ReadError::Stale))) = &summary
    {
        return Err(error.clone());
    }
    if want_transcript
        && let Some(Err(error @ (ReadError::AuthRequired | ReadError::Stale))) = &transcript
    {
        return Err(error.clone());
    }
    let summary_failed = want_summary && matches!(summary, Some(Err(_)));
    let transcript_failed = want_transcript && matches!(transcript, Some(Err(_)));
    if (want_summary && !want_transcript && summary_failed)
        || (want_transcript && !want_summary && transcript_failed)
        || (want_summary && want_transcript && summary_failed && transcript_failed)
    {
        if want_summary && let Some(Err(error)) = &summary {
            return Err(error.clone());
        }
        if want_transcript && let Some(Err(error)) = &transcript {
            return Err(error.clone());
        }
    }
    Ok((
        summary.and_then(Result::ok),
        transcript.and_then(Result::ok),
    ))
}

fn scrub_text(text: String, guid: &str) -> String {
    if guid.is_empty() || !text.contains(guid) {
        text
    } else {
        text.replace(guid, "[已隐藏]")
    }
}

fn scrub_summary(mut summary: ClassSummary, guid: &str) -> ClassSummary {
    if guid.is_empty() {
        return summary;
    }
    summary.summary = summary.summary.map(|text| scrub_text(text, guid));
    for keyword in &mut summary.keywords {
        *keyword = scrub_text(std::mem::take(keyword), guid);
    }
    for item in &mut summary.qa {
        item.question = scrub_text(std::mem::take(&mut item.question), guid);
        item.answer = scrub_text(std::mem::take(&mut item.answer), guid);
    }
    for chapter in &mut summary.chapters {
        chapter.headline = scrub_text(std::mem::take(&mut chapter.headline), guid);
        chapter.summary = scrub_text(std::mem::take(&mut chapter.summary), guid);
    }
    summary
}

fn scrub_transcript(mut transcript: Transcript, guid: &str) -> Transcript {
    if guid.is_empty() {
        return transcript;
    }
    for segment in &mut transcript.segments {
        segment.text = scrub_text(std::mem::take(&mut segment.text), guid);
    }
    transcript
}

#[test]
fn 笔记导出来源合并保留部分成功并在认证失效时中止() {
    let summary = ClassSummary {
        summary: Some("导数".into()),
        ..ClassSummary::default()
    };
    let (got_summary, got_transcript) = resolve_notes_sources(
        true,
        true,
        Some(Ok(summary)),
        Some(Err(ReadError::Unavailable)),
    )
    .unwrap();
    assert!(got_summary.is_some());
    assert!(got_transcript.is_none());

    assert_eq!(
        resolve_notes_sources(
            true,
            true,
            Some(Ok(ClassSummary::default())),
            Some(Err(ReadError::AuthRequired)),
        )
        .unwrap_err(),
        ReadError::AuthRequired
    );
    assert_eq!(
        resolve_notes_sources(
            false,
            true,
            Some(Err(ReadError::Unavailable)),
            Some(Ok(Transcript { segments: vec![] })),
        )
        .map(|(summary, transcript)| (summary.is_none(), transcript.is_some())),
        Ok((true, true))
    );
}
