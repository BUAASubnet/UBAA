part of 'assistant.dart';

Stream<RecordingStudyReply> _askRecording(
  AccountAssistant owner,
  RecordingStudyRequest request,
  AiModelProfile profile,
) {
  final revision = owner._revision;
  BridgeAiTurn? turn;
  late final StreamController<RecordingStudyReply> output;
  Future<void> start() async {
    try {
      owner._check(revision);
      final active = await owner._begin(expectedProfile: profile);
      turn = active.turn;
      if (!output.hasListener) return;
      final result = await active.turn.askRecording(
        request: _recordingRequest(request),
      );
      await owner._validateOwner(revision);
      if (!output.hasListener) return;
      output.add(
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
        ),
      );
    } on Object catch (e) {
      if (output.hasListener) output.addError(_safe(e));
    } finally {
      owner._release(turn);
      turn = null;
      await output.close();
    }
  }

  output = StreamController(onListen: start, onCancel: () => turn?.cancel());
  return output.stream;
}

BridgeRecordingRequest _recordingRequest(RecordingStudyRequest input) {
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
