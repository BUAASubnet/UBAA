//! 只接收当前回放已加载的时间轴资料，接口中不传递播放地址和历史句柄。
use super::{BridgeAiError, BridgeAiTurn};
use crate::api::read::spoc_classroom::{BridgeClassroomSummary, BridgeClassroomTranscript};
use ubaa_ai::transcript::{Coverage, Recording, RecordingReply, Source, TranscriptTask};
use ubaa_core::facade as core;

pub enum BridgeRecordingTask {
    Question,
    Review,
    Weakness,
}

pub struct BridgeRecordingRequest {
    pub course_id: String,
    pub sub_id: String,
    pub resource_guid: String,
    pub transcript: Option<BridgeClassroomTranscript>,
    pub summary: Option<BridgeClassroomSummary>,
    pub task: BridgeRecordingTask,
    pub prompt: String,
}

pub struct BridgeRecordingCitation {
    pub number: usize,
    pub source: String,
    pub begin_ms: Option<u64>,
    pub excerpt: String,
    pub answer: Option<String>,
}

pub struct BridgeRecordingReply {
    pub answer: Option<String>,
    pub coverage: Option<String>,
    pub citations: Vec<BridgeRecordingCitation>,
}

impl From<RecordingReply> for BridgeRecordingReply {
    fn from(reply: RecordingReply) -> Self {
        Self {
            answer: reply.answer,
            coverage: match reply.evidence.coverage {
                Coverage::NoTranscript => Some("本节没有可用的逐字稿，仅依据其他课堂资料。".into()),
                Coverage::Partial => Some("本节资料不完整，仅依据可用片段。".into()),
                Coverage::Available => None,
            },
            citations: reply
                .evidence
                .untrusted_evidence
                .into_iter()
                .map(|item| BridgeRecordingCitation {
                    number: item.number,
                    source: match item.source {
                        Source::Transcript => "逐字稿",
                        Source::Chapter => "章节",
                        Source::QuestionAnswer => "课堂问答",
                        Source::Summary => "课堂摘要",
                    }
                    .into(),
                    begin_ms: item.begin_ms,
                    excerpt: item.excerpt,
                    answer: item.answer,
                })
                .collect(),
        }
    }
}

fn transcript(data: BridgeClassroomTranscript) -> core::Transcript {
    core::Transcript {
        segments: data
            .segments
            .into_iter()
            .map(|s| core::TranscriptSegment {
                begin_ms: s.begin_ms,
                end_ms: s.end_ms,
                text: s.text,
            })
            .collect(),
    }
}
fn summary(data: BridgeClassroomSummary) -> core::ClassSummary {
    core::ClassSummary {
        summary: data.summary,
        qa: data
            .qa
            .into_iter()
            .map(|q| core::ClassQuestion {
                question: q.question,
                answer: q.answer,
                start_ms: q.start_ms,
            })
            .collect(),
        chapters: data
            .chapters
            .into_iter()
            .map(|c| core::ClassChapter {
                start_ms: c.start_ms,
                end_ms: c.end_ms,
                headline: c.headline,
                summary: c.summary,
            })
            .collect(),
        ..Default::default()
    }
}

impl BridgeAiTurn {
    /// 只交付核对引用后的最终回答。取消时丢弃模型流和本轮内存索引。
    /// # Errors
    /// 账号、接收方、课堂资料或服务不可用。
    pub async fn ask_recording(
        &self,
        request: BridgeRecordingRequest,
    ) -> Result<BridgeRecordingReply, BridgeAiError> {
        let recording = Recording {
            course_id: request.course_id,
            sub_id: request.sub_id,
            resource_guid: request.resource_guid,
        };
        let prompt = request.prompt.trim().to_owned();
        let task = match request.task {
            BridgeRecordingTask::Question => TranscriptTask::Question(prompt),
            BridgeRecordingTask::Review => {
                TranscriptTask::Review((!prompt.is_empty()).then_some(prompt))
            }
            BridgeRecordingTask::Weakness => TranscriptTask::Weakness(prompt),
        };
        self.while_active(self.assistant.ask_recording(
            recording,
            request.transcript.map(transcript).as_ref(),
            request.summary.map(summary).as_ref(),
            task,
        ))
        .await
        .map(Into::into)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::api::read::spoc_classroom::BridgeClassroomTranscriptSegment;
    use ubaa_ai::transcript::{Citation, TranscriptAnswer};

    #[test]
    fn recording_round_trip_keeps_milliseconds_and_untimed_summary() {
        let text = transcript(BridgeClassroomTranscript {
            segments: vec![BridgeClassroomTranscriptSegment {
                begin_ms: 4012,
                end_ms: 6123,
                text: "第二段".into(),
            }],
        });
        let segment = &text.segments[0];
        assert_eq!((segment.begin_ms, segment.end_ms), (4012, 6123));
        let citation = |number, source, begin_ms| Citation {
            number,
            source,
            begin_ms,
            end_ms: None,
            excerpt: "本机引文".into(),
            answer: None,
            hint: None,
        };
        let reply = BridgeRecordingReply::from(RecordingReply {
            answer: None,
            evidence: TranscriptAnswer {
                coverage: Coverage::Partial,
                untrusted_evidence: vec![
                    citation(1, Source::Transcript, Some(segment.begin_ms)),
                    citation(2, Source::Summary, None),
                ],
            },
        });
        assert!(reply.coverage.is_some());
        assert_eq!(reply.citations[0].begin_ms, Some(4012));
        assert_eq!(reply.citations[1].begin_ms, None);
    }
}
