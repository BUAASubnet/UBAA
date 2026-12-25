use super::{BridgeReadMeta, BridgeReadMode};
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{
    ClassSummary, ClassroomNotesExportOptions, ClassroomNotesMetadata, ClassroomSlideExportPlan,
    ClassroomSlideExportProgress, ClassroomSlidePdfReceipt, FormattedClassroomNotes,
    PlaybackSource, SlideTimeline, Transcript,
};
use ubaa_core::facade::{self as core, RecoveryTarget};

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
    pub sources: Vec<PlaybackSource>,
}

/// 课堂 PPT 导出的本进程进度与取消控制柄，不占用网络客户端锁。
pub struct BridgeClassroomSlideExportProgressHandle {
    pub(crate) control: core::ClassroomSlideExportControl,
}

#[flutter_rust_bridge::frb(ignore)]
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
    pub fn progress(&self) -> ClassroomSlideExportProgress {
        self.control.progress()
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
            sources: value.sources,
        }
    }
}

impl BridgeClient {
    pub async fn spoc_classroom_catalog(
        &self,
        kcid: String,
    ) -> Result<(BridgeClassroomCatalog, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::SpocClassroom), || {
                client.spoc_classroom_catalog(&kcid)
            })
            .await
            .map(|(data, meta)| (data.into(), meta))
    }

    pub async fn spoc_classroom_session(
        &self,
        course_id: String,
        sub_id: String,
    ) -> Result<(BridgeClassroomSession, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::SpocClassroom), || {
                client.spoc_classroom_session(&course_id, &sub_id)
            })
            .await
            .map(|(data, meta)| (data.into(), meta))
    }

    pub async fn spoc_classroom_transcript(
        &self,
        sub_id: String,
        resource_guid: String,
    ) -> Result<(Transcript, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::SpocClassroom), || {
                client.spoc_classroom_transcript(&sub_id, &resource_guid)
            })
            .await
    }

    pub async fn spoc_classroom_summary(
        &self,
        sub_id: String,
        resource_guid: String,
    ) -> Result<(ClassSummary, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::SpocClassroom), || {
                client.spoc_classroom_summary(&sub_id, &resource_guid)
            })
            .await
    }

    pub async fn spoc_classroom_slides(
        &self,
        course_id: String,
        sub_id: String,
        resource_guid: String,
    ) -> Result<(SlideTimeline, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::SpocClassroom), || {
                client.spoc_classroom_slides(&course_id, &sub_id, &resource_guid)
            })
            .await
    }

    #[flutter_rust_bridge::frb(sync)]
    pub fn format_classroom_notes(
        metadata: ClassroomNotesMetadata,
        summary: Option<ClassSummary>,
        transcript: Option<Transcript>,
        options: ClassroomNotesExportOptions,
    ) -> Result<FormattedClassroomNotes, BridgeError> {
        core::UbaaClient::format_classroom_notes(
            &metadata,
            summary.as_ref(),
            transcript.as_ref(),
            options,
        )
        .map_err(|error| BridgeError::from_core(error, None))
    }

    pub async fn prepare_classroom_slide_export_with_progress(
        urls: Vec<String>,
        work_dir: String,
        progress: &BridgeClassroomSlideExportProgressHandle,
    ) -> Result<ClassroomSlideExportPlan, BridgeError> {
        core::UbaaClient::prepare_classroom_slide_export_with_progress(
            &urls,
            std::path::Path::new(&work_dir),
            Some(&progress.control),
        )
        .await
        .map_err(|error| BridgeError::from_core(error, None))
    }

    pub async fn export_classroom_slides_pdf_with_progress(
        image_paths: Vec<String>,
        dest_path: String,
        progress: &BridgeClassroomSlideExportProgressHandle,
    ) -> Result<ClassroomSlidePdfReceipt, BridgeError> {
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
        .map_err(|error| BridgeError::from_core(error, None))
    }
}
