import 'dart:typed_data';

import '../../assistant.dart';
import 'models.dart';
import 'transcript.dart';

export 'transcript.dart';

enum RecordingStudyTask { question, review, weakness }

/// 仅供播放页按教师路构造，内容与标识一起交给本机检索，不包含播放地址。
final class RecordingStudyRequest {
  const RecordingStudyRequest({
    required this.courseId,
    required this.subId,
    required this.resourceGuid,
    required this.task,
    required this.prompt,
    this.history = const [],
    this.transcript,
    this.summary,
    this.slide,
  });
  final String courseId, subId, resourceGuid, prompt;
  final List<(String, String)> history;
  final RecordingStudyTask task;
  final ClassroomTranscript? transcript;
  final ClassroomSummary? summary;
  final RecordingSlideText? slide;
}

typedef RecordingCitation = ({
  int number,
  String source,
  int? beginMs,
  String excerpt,
  String? answer,
});

final class RecordingStudyReply {
  const RecordingStudyReply({
    this.answer,
    this.coverage,
    required this.citations,
  });
  final String? answer, coverage;
  final List<RecordingCitation> citations;
}

abstract interface class RecordingStudyService {
  Future<List<AiModelProfile>> profiles();
  Stream<void> get recordingInvalidated;

  /// 仅用户在预览中确认的单页 PNG。取消订阅即停止请求。
  Stream<String> recognizeSlide(
    Uint8List png, {
    required AiModelProfile expectedProfile,
  });

  /// 每轮只交付一次核对过引用的结果。取消订阅即停止生成。
  Stream<RecordingStudyReply> askRecording(
    RecordingStudyRequest request, {
    required AiModelProfile expectedProfile,
  });
}
