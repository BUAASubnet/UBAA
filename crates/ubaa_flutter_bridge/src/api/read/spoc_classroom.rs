use crate::api::client::{BridgeClient, BridgeError, BridgeRouteDecision};
use ubaa_core::facade as core;
use ubaa_runtime::RecoveryTarget;

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeClassroomStatus {
    Live,
    Replay,
    NoReplay,
    Upcoming,
    TencentMeeting,
    Other,
}

impl From<core::ClassroomStatus> for BridgeClassroomStatus {
    fn from(value: core::ClassroomStatus) -> Self {
        match value {
            core::ClassroomStatus::Live => Self::Live,
            core::ClassroomStatus::Replay => Self::Replay,
            core::ClassroomStatus::NoReplay => Self::NoReplay,
            core::ClassroomStatus::Upcoming => Self::Upcoming,
            core::ClassroomStatus::Other { .. } => Self::Other,
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeClassroomPlaybackKind {
    Teacher,
    Slides,
    Student,
}

impl From<core::PlaybackKind> for BridgeClassroomPlaybackKind {
    fn from(value: core::PlaybackKind) -> Self {
        match value {
            core::PlaybackKind::Teacher => Self::Teacher,
            core::PlaybackKind::Slides => Self::Slides,
            core::PlaybackKind::Student => Self::Student,
        }
    }
}

pub struct BridgeClassroomCatalog {
    pub course_id: String,
    pub title: String,
    pub teachers: Vec<String>,
    pub term_name: String,
    pub sessions: Vec<BridgeClassroomSessionSummary>,
}

pub struct BridgeClassroomSessionSummary {
    pub sub_id: String,
    pub title: String,
    pub week: Option<u32>,
    pub start_secs: i64,
    pub end_secs: i64,
    pub room: String,
    pub lecturer: String,
    pub status: BridgeClassroomStatus,
}

pub struct BridgeClassroomSession {
    pub title: String,
    pub start_secs: i64,
    pub end_secs: i64,
    pub status: BridgeClassroomStatus,
    pub sources: Vec<BridgeClassroomPlaybackSource>,
}

pub struct BridgeClassroomPlaybackSource {
    pub kind: BridgeClassroomPlaybackKind,
    pub url: String,
    pub duration_secs: Option<u64>,
    pub time_offset_secs: Option<i64>,
    pub resource_guid: Option<String>,
}

pub struct BridgeClassroomTranscript {
    pub segments: Vec<BridgeClassroomTranscriptSegment>,
}

pub struct BridgeClassroomTranscriptSegment {
    pub begin_ms: u64,
    pub end_ms: u64,
    pub text: String,
}

pub struct BridgeClassroomSummary {
    pub summary: Option<String>,
    pub keywords: Vec<String>,
    pub qa: Vec<BridgeClassroomQuestion>,
    pub chapters: Vec<BridgeClassroomChapter>,
}

pub struct BridgeClassroomQuestion {
    pub question: String,
    pub answer: String,
    pub start_ms: u64,
}

pub struct BridgeClassroomChapter {
    pub start_ms: u64,
    pub end_ms: u64,
    pub headline: String,
    pub summary: String,
}

pub struct BridgeClassroomSlides {
    pub slides: Vec<BridgeClassroomSlide>,
}

pub struct BridgeClassroomSlide {
    pub offset_ms: u64,
    pub image_url: String,
    pub thumb_url: String,
}

pub struct BridgeRoutedClassroomCatalog {
    pub data: BridgeClassroomCatalog,
    pub route: BridgeRouteDecision,
}

pub struct BridgeRoutedClassroomSession {
    pub data: BridgeClassroomSession,
    pub route: BridgeRouteDecision,
}

pub struct BridgeRoutedClassroomTranscript {
    pub data: BridgeClassroomTranscript,
    pub route: BridgeRouteDecision,
}

pub struct BridgeRoutedClassroomSummary {
    pub data: BridgeClassroomSummary,
    pub route: BridgeRouteDecision,
}

pub struct BridgeRoutedClassroomSlides {
    pub data: BridgeClassroomSlides,
    pub route: BridgeRouteDecision,
}

#[expect(
    clippy::struct_excessive_bools,
    reason = "四项清洗标记各自独立，直接投影给 Dart 筛选器"
)]
pub struct BridgeClassroomSlideExportItem {
    pub index: u32,
    pub local_path: Option<String>,
    pub width: u32,
    pub height: u32,
    pub byte_len: u64,
    pub is_iclass_signin: bool,
    pub has_other_qr: bool,
    pub is_dark_blank: bool,
    pub duplicate_of_next: bool,
}

pub struct BridgeClassroomSlideExportPlan {
    pub items: Vec<BridgeClassroomSlideExportItem>,
    pub failed_count: u32,
}

pub struct BridgeClassroomSlidePdfReceipt {
    pub page_count: u32,
    pub byte_len: u64,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum BridgeClassroomSlideExportPhase {
    Preparing,
    Downloading,
    Analyzing,
    GeneratingPdf,
    WritingPdf,
    Completed,
    Failed,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct BridgeClassroomSlideExportProgress {
    pub phase: BridgeClassroomSlideExportPhase,
    pub completed: u32,
    pub total: u32,
}

/// 课堂 PPT 导出的本进程进度与取消控制柄，不占用网络客户端锁。
pub struct BridgeClassroomSlideExportProgressHandle {
    pub(crate) control: core::ClassroomSlideExportControl,
}

impl Default for BridgeClassroomSlideExportProgressHandle {
    fn default() -> Self {
        Self::new()
    }
}

impl BridgeClassroomSlideExportProgressHandle {
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn new() -> Self {
        Self {
            control: core::ClassroomSlideExportControl::new(),
        }
    }

    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn progress(&self) -> BridgeClassroomSlideExportProgress {
        self.control.progress().into()
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn cancel(&self) {
        self.control.cancel();
    }
}

impl From<core::ClassroomCatalog> for BridgeClassroomCatalog {
    fn from(value: core::ClassroomCatalog) -> Self {
        Self {
            course_id: value.course_id,
            title: value.title,
            teachers: value.teachers,
            term_name: value.term_name,
            sessions: value
                .sessions
                .into_iter()
                .map(|period| BridgeClassroomSessionSummary {
                    sub_id: period.sub_id,
                    title: period.title,
                    week: period.week,
                    start_secs: period.start_secs,
                    end_secs: period.end_secs,
                    room: period.room,
                    lecturer: period.lecturer,
                    status: if period.tencent_meeting {
                        BridgeClassroomStatus::TencentMeeting
                    } else {
                        period.status.into()
                    },
                })
                .collect(),
        }
    }
}

impl From<core::ClassroomSession> for BridgeClassroomSession {
    fn from(value: core::ClassroomSession) -> Self {
        Self {
            title: value.title,
            start_secs: value.start_secs,
            end_secs: value.end_secs,
            status: value.status.into(),
            sources: value
                .sources
                .into_iter()
                .map(|source| BridgeClassroomPlaybackSource {
                    kind: source.kind.into(),
                    url: source.url,
                    duration_secs: source.duration_secs,
                    time_offset_secs: source.time_offset_secs,
                    resource_guid: source.resource_guid,
                })
                .collect(),
        }
    }
}

impl From<core::Transcript> for BridgeClassroomTranscript {
    fn from(value: core::Transcript) -> Self {
        Self {
            segments: value
                .segments
                .into_iter()
                .map(|segment| BridgeClassroomTranscriptSegment {
                    begin_ms: segment.begin_ms,
                    end_ms: segment.end_ms,
                    text: segment.text,
                })
                .collect(),
        }
    }
}

impl From<core::ClassSummary> for BridgeClassroomSummary {
    fn from(value: core::ClassSummary) -> Self {
        Self {
            summary: value.summary,
            keywords: value.keywords,
            qa: value
                .qa
                .into_iter()
                .map(|item| BridgeClassroomQuestion {
                    question: item.question,
                    answer: item.answer,
                    start_ms: item.start_ms,
                })
                .collect(),
            chapters: value
                .chapters
                .into_iter()
                .map(|item| BridgeClassroomChapter {
                    start_ms: item.start_ms,
                    end_ms: item.end_ms,
                    headline: item.headline,
                    summary: item.summary,
                })
                .collect(),
        }
    }
}

impl From<core::SlideTimeline> for BridgeClassroomSlides {
    fn from(value: core::SlideTimeline) -> Self {
        Self {
            slides: value
                .slides
                .into_iter()
                .map(|slide| BridgeClassroomSlide {
                    offset_ms: slide.offset_ms,
                    image_url: slide.image_url,
                    thumb_url: slide.thumb_url,
                })
                .collect(),
        }
    }
}

impl From<core::ClassroomSlideExportItem> for BridgeClassroomSlideExportItem {
    fn from(value: core::ClassroomSlideExportItem) -> Self {
        Self {
            index: value.index,
            local_path: value.local_path,
            width: value.width,
            height: value.height,
            byte_len: value.byte_len,
            is_iclass_signin: value.is_iclass_signin,
            has_other_qr: value.has_other_qr,
            is_dark_blank: value.is_dark_blank,
            duplicate_of_next: value.duplicate_of_next,
        }
    }
}

impl From<core::ClassroomSlideExportPlan> for BridgeClassroomSlideExportPlan {
    fn from(value: core::ClassroomSlideExportPlan) -> Self {
        Self {
            items: value.items.into_iter().map(Into::into).collect(),
            failed_count: value.failed_count,
        }
    }
}

impl From<core::ClassroomSlidePdfReceipt> for BridgeClassroomSlidePdfReceipt {
    fn from(value: core::ClassroomSlidePdfReceipt) -> Self {
        Self {
            page_count: value.page_count,
            byte_len: value.byte_len,
        }
    }
}

impl From<core::ClassroomSlideExportPhase> for BridgeClassroomSlideExportPhase {
    fn from(value: core::ClassroomSlideExportPhase) -> Self {
        match value {
            core::ClassroomSlideExportPhase::Preparing => Self::Preparing,
            core::ClassroomSlideExportPhase::Downloading => Self::Downloading,
            core::ClassroomSlideExportPhase::Analyzing => Self::Analyzing,
            core::ClassroomSlideExportPhase::GeneratingPdf => Self::GeneratingPdf,
            core::ClassroomSlideExportPhase::WritingPdf => Self::WritingPdf,
            core::ClassroomSlideExportPhase::Completed => Self::Completed,
            core::ClassroomSlideExportPhase::Failed => Self::Failed,
        }
    }
}

impl From<core::ClassroomSlideExportProgress> for BridgeClassroomSlideExportProgress {
    fn from(value: core::ClassroomSlideExportProgress) -> Self {
        Self {
            phase: value.phase.into(),
            completed: value.completed,
            total: value.total,
        }
    }
}

impl BridgeClient {
    pub async fn spoc_classroom_catalog(
        &self,
        kcid: String,
    ) -> Result<BridgeRoutedClassroomCatalog, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::SpocClassroom),
                move |client| Box::pin(async move { client.spoc_classroom_catalog(&kcid).await }),
                BridgeClassroomCatalog::from,
            )
            .await?;
        Ok(BridgeRoutedClassroomCatalog { data, route })
    }

    pub async fn spoc_classroom_session(
        &self,
        course_id: String,
        sub_id: String,
    ) -> Result<BridgeRoutedClassroomSession, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::SpocClassroom),
                move |client| {
                    Box::pin(
                        async move { client.spoc_classroom_session(&course_id, &sub_id).await },
                    )
                },
                BridgeClassroomSession::from,
            )
            .await?;
        Ok(BridgeRoutedClassroomSession { data, route })
    }

    pub async fn spoc_classroom_transcript(
        &self,
        sub_id: String,
        resource_guid: String,
    ) -> Result<BridgeRoutedClassroomTranscript, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::SpocClassroom),
                move |client| {
                    Box::pin(async move {
                        client
                            .spoc_classroom_transcript(&sub_id, &resource_guid)
                            .await
                    })
                },
                BridgeClassroomTranscript::from,
            )
            .await?;
        Ok(BridgeRoutedClassroomTranscript { data, route })
    }

    pub async fn spoc_classroom_summary(
        &self,
        sub_id: String,
        resource_guid: String,
    ) -> Result<BridgeRoutedClassroomSummary, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::SpocClassroom),
                move |client| {
                    Box::pin(
                        async move { client.spoc_classroom_summary(&sub_id, &resource_guid).await },
                    )
                },
                BridgeClassroomSummary::from,
            )
            .await?;
        Ok(BridgeRoutedClassroomSummary { data, route })
    }

    pub async fn spoc_classroom_slides(
        &self,
        course_id: String,
        sub_id: String,
        resource_guid: String,
    ) -> Result<BridgeRoutedClassroomSlides, BridgeError> {
        let (data, route) = self
            .execute_read(
                Some(RecoveryTarget::SpocClassroom),
                move |client| {
                    Box::pin(async move {
                        client
                            .spoc_classroom_slides(&course_id, &sub_id, &resource_guid)
                            .await
                    })
                },
                BridgeClassroomSlides::from,
            )
            .await?;
        Ok(BridgeRoutedClassroomSlides { data, route })
    }

    pub async fn prepare_classroom_slide_export(
        urls: Vec<String>,
        work_dir: String,
    ) -> Result<BridgeClassroomSlideExportPlan, BridgeError> {
        core::UbaaClient::prepare_classroom_slide_export(&urls, std::path::Path::new(&work_dir))
            .await
            .map(BridgeClassroomSlideExportPlan::from)
            .map_err(|error| BridgeError::from_core(error, None))
    }

    pub async fn prepare_classroom_slide_export_with_progress(
        urls: Vec<String>,
        work_dir: String,
        progress: &BridgeClassroomSlideExportProgressHandle,
    ) -> Result<BridgeClassroomSlideExportPlan, BridgeError> {
        core::UbaaClient::prepare_classroom_slide_export_with_progress(
            &urls,
            std::path::Path::new(&work_dir),
            Some(&progress.control),
        )
        .await
        .map(BridgeClassroomSlideExportPlan::from)
        .map_err(|error| BridgeError::from_core(error, None))
    }

    pub async fn export_classroom_slides_pdf(
        image_paths: Vec<String>,
        dest_path: String,
    ) -> Result<BridgeClassroomSlidePdfReceipt, BridgeError> {
        let paths: Vec<std::path::PathBuf> = image_paths
            .into_iter()
            .map(std::path::PathBuf::from)
            .collect();
        core::UbaaClient::export_classroom_slides_pdf(&paths, std::path::Path::new(&dest_path))
            .await
            .map(BridgeClassroomSlidePdfReceipt::from)
            .map_err(|error| BridgeError::from_core(error, None))
    }

    pub async fn export_classroom_slides_pdf_with_progress(
        image_paths: Vec<String>,
        dest_path: String,
        progress: &BridgeClassroomSlideExportProgressHandle,
    ) -> Result<BridgeClassroomSlidePdfReceipt, BridgeError> {
        let paths: Vec<std::path::PathBuf> = image_paths
            .into_iter()
            .map(std::path::PathBuf::from)
            .collect();
        core::UbaaClient::export_classroom_slides_pdf_with_progress(
            &paths,
            std::path::Path::new(&dest_path),
            Some(&progress.control),
        )
        .await
        .map(BridgeClassroomSlidePdfReceipt::from)
        .map_err(|error| BridgeError::from_core(error, None))
    }
}
