import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

RecordingStudyReply fromRecordingReply(BridgeRecordingReply result) =>
    RecordingStudyReply(
      answer: result.answer,
      coverage: result.coverage,
      citations: [
        for (final c in result.citations)
          (
            number: c.number.toInt(),
            source: c.source,
            beginMs: c.beginMs?.toInt(),
            excerpt: c.excerpt,
            answer: c.answer,
          ),
      ],
    );

BridgeRecordingRequest toRecordingRequest(RecordingStudyRequest input) {
  final text = input.transcript;
  final summary = input.summary;
  return BridgeRecordingRequest(
    courseId: input.courseId,
    subId: input.subId,
    resourceGuid: input.resourceGuid,
    prompt: input.prompt,
    task: switch (input.task) {
      RecordingStudyTask.question => BridgeRecordingTask.question,
      RecordingStudyTask.review => BridgeRecordingTask.review,
      RecordingStudyTask.weakness => BridgeRecordingTask.weakness,
    },
    transcript: text == null
        ? null
        : BridgeClassroomTranscript(
            segments: [
              for (final s in text.segments)
                BridgeClassroomTranscriptSegment(
                  beginMs: BigInt.from(s.beginMs),
                  endMs: BigInt.from(s.endMs),
                  text: s.text,
                ),
            ],
          ),
    summary: summary == null
        ? null
        : BridgeClassroomSummary(
            summary: summary.summary,
            keywords: const [],
            qa: [
              for (final q in summary.qa)
                BridgeClassroomQuestion(
                  question: q.question,
                  answer: q.answer,
                  startMs: BigInt.from(q.startMs),
                ),
            ],
            chapters: [
              for (final c in summary.chapters)
                BridgeClassroomChapter(
                  startMs: BigInt.from(c.startMs),
                  endMs: BigInt.from(c.endMs),
                  headline: c.headline,
                  summary: c.summary,
                ),
            ],
          ),
  );
}
