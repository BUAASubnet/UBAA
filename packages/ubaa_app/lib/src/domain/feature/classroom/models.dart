import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeClassroomCatalog,
        BridgeClassroomSessionSummary,
        BridgeClassroomSession,
        BridgeClassroomStatus,
        PlaybackSource,
        PlaybackKind,
        Transcript,
        TranscriptSegment,
        ClassSummary,
        ClassQuestion,
        ClassChapter,
        SlideTimeline,
        ClassSlide,
        ClassroomNotesExportOptions,
        ClassroomNotesMetadata,
        ClassroomSlideExportProgress,
        ClassroomSlidePdfReceipt;

import '../../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeClassroomCatalog,
        BridgeClassroomSessionSummary,
        BridgeClassroomSession,
        BridgeClassroomStatus,
        PlaybackSource,
        PlaybackKind,
        Transcript,
        TranscriptSegment,
        ClassSummary,
        ClassQuestion,
        ClassChapter,
        SlideTimeline,
        ClassSlide,
        ClassroomNotesExportOptions,
        ClassroomNotesFormat,
        ClassroomNotesMetadata,
        ClassroomSlideExportPhase,
        ClassroomSlideExportProgress,
        ClassroomSlidePdfReceipt;

typedef ClassroomCatalog = BridgeClassroomCatalog;
typedef ClassroomSessionSummary = BridgeClassroomSessionSummary;
typedef ClassroomSession = BridgeClassroomSession;
typedef ClassroomStatus = BridgeClassroomStatus;
typedef ClassroomPlaybackSource = PlaybackSource;
typedef ClassroomPlaybackKind = PlaybackKind;
typedef ClassroomTranscript = Transcript;
typedef ClassroomTranscriptSegment = TranscriptSegment;
typedef ClassroomSummary = ClassSummary;
typedef ClassroomQuestion = ClassQuestion;
typedef ClassroomChapter = ClassChapter;
typedef ClassroomSlides = SlideTimeline;
typedef ClassroomSlide = ClassSlide;

/// 页面内发起的课堂在线读取，返回各次读取的实际路线。
abstract interface class ClassroomService {
  Future<ReadResult<ClassroomCatalog>> catalog(String kcid);
  Future<ReadResult<ClassroomSession>> session(String courseId, String subId);
  Future<ReadResult<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  );
  Future<ReadResult<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  );
  Future<ReadResult<ClassroomSlides>> slides(
    String courseId,
    String subId,
    String resourceGuid,
  );
}

final class ClassroomSlideExportItem {
  const ClassroomSlideExportItem({
    required this.index,
    required this.offsetMs,
    required this.imageUrl,
    required this.thumbUrl,
    required this.isAvailable,
    required this.width,
    required this.height,
    required this.byteLen,
    required this.isIclassSignin,
    required this.hasOtherQr,
    required this.isDarkBlank,
    required this.duplicateOfNext,
  });

  final int index, offsetMs, width, height, byteLen;
  final String imageUrl, thumbUrl;
  final bool isAvailable,
      isIclassSignin,
      hasOtherQr,
      isDarkBlank,
      duplicateOfNext;
}

extension ClassroomSlideExportProgressX on ClassroomSlideExportProgress {
  double? get fraction =>
      total > 0 ? (completed / total).clamp(0.0, 1.0).toDouble() : null;
}

abstract interface class ClassroomSlideExportSession {
  List<ClassroomSlideExportItem> get items;
  int get failedCount;
  Future<Uint8List?> readPreviewBytes(int index);
  Future<ClassroomSlidePdfReceipt?> exportPdf(
    List<int> selectedIndices, {
    required String suggestedFileName,
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  });
  Future<void> dispose();
}

/// 课堂摘要、章节与逐字稿导出文件回执。
final class ClassroomNotesExportReceipt {
  const ClassroomNotesExportReceipt({
    required this.fileName,
    required this.byteLen,
    required this.includedSummary,
    required this.includedChapters,
    required this.includedTranscript,
  });

  final String fileName;
  final int byteLen;
  final bool includedSummary, includedChapters, includedTranscript;
}

typedef ClassroomNotesExporter =
    Future<ClassroomNotesExportReceipt?> Function({
      required ClassroomNotesMetadata metadata,
      ClassroomSummary? summary,
      ClassroomTranscript? transcript,
      required ClassroomNotesExportOptions options,
      required bool Function() isCurrent,
    });
