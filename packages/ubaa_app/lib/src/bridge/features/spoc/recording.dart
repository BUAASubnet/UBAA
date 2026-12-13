import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

RecordingStudyReply _fromRecordingReply(BridgeRecordingReply result) =>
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

BridgeRecordingRequest _toRecordingRequest(RecordingStudyRequest input) {
  final slide = input.slide;
  final text = input.transcript;
  final summary = input.summary;
  return BridgeRecordingRequest(
    slide: slide == null
        ? null
        : BridgeRecordingSlide(
            page: slide.page,
            beginMs: BigInt.from(slide.beginMs),
            text: slide.text,
          ),
    courseId: input.courseId,
    subId: input.subId,
    resourceGuid: input.resourceGuid,
    prompt: input.prompt,
    history: input.history,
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

/// 课堂临时请求只使用单轮句柄，不创建或打开对话。
extension ClassroomRecordingTurn on BridgeAiTurn {
  Future<RecordingStudyReply> studyPage(RecordingStudyRequest request) async =>
      _fromRecordingReply(
        await askRecording(request: _toRecordingRequest(request)),
      );
  Future<String> recognizePage(List<int> png) async {
    try {
      return await recognizeRecordingSlide(png: png);
    } on BridgeAiError catch (error) {
      if (error.failure == BridgeAiFailure.configuration ||
          error.failure == BridgeAiFailure.invalidResponse) {
        throw const AiException('未取得可用的识别结果。请检查模型与服务接口是否支持图像输入。');
      }
      rethrow;
    }
  }
}
