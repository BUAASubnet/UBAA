use super::{CampusClient, ReadError, ReadResult};
use ubaa_core::facade::{
    ClassSummary, ClassroomCatalog, ClassroomStatus, PlaybackKind, Transcript,
};

pub enum RecordingQuery {
    Catalog(String),
    Summary { course_id: String, sub_id: String },
    Transcript { course_id: String, sub_id: String },
}

pub enum RecordingFacts {
    Catalog(ClassroomCatalog),
    Summary(String, ClassSummary),
    Transcript(String, Transcript),
}

impl CampusClient {
    pub(super) async fn recording(&self, query: RecordingQuery) -> ReadResult<RecordingFacts> {
        let (course_id, sub_id, summary) = match query {
            RecordingQuery::Catalog(course) => {
                let mut catalog = self.client.spoc_classroom_catalog(&course).await?.data;
                catalog.sessions.retain(|session| {
                    session.status == ClassroomStatus::Replay
                        && !session.sub_id.is_empty()
                        && !session.tencent_meeting
                });
                return Ok(RecordingFacts::Catalog(catalog));
            }
            RecordingQuery::Summary { course_id, sub_id } => (course_id, sub_id, true),
            RecordingQuery::Transcript { course_id, sub_id } => (course_id, sub_id, false),
        };
        let session = self
            .client
            .spoc_classroom_session(&course_id, &sub_id)
            .await?
            .data;
        if session.status != ClassroomStatus::Replay {
            return Err(ReadError::Stale);
        }
        let guid = session
            .sources
            .into_iter()
            .find(|source| source.kind == PlaybackKind::Teacher)
            .and_then(|source| source.resource_guid)
            .filter(|value| !value.is_empty())
            .ok_or(ReadError::Unavailable)?;
        if summary {
            let data = self
                .client
                .spoc_classroom_summary(&sub_id, &guid)
                .await?
                .data;
            Ok(RecordingFacts::Summary(guid, data))
        } else {
            let data = self
                .client
                .spoc_classroom_transcript(&sub_id, &guid)
                .await?
                .data;
            Ok(RecordingFacts::Transcript(guid, data))
        }
    }
}
