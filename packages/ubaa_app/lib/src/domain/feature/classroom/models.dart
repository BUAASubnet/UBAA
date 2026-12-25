import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ClassroomNotesExportOptions,
        ClassroomNotesMetadata,
        ClassroomSlideExportProgress,
        ClassroomSlidePdfReceipt;

import '../../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ClassroomNotesExportOptions,
        ClassroomNotesFormat,
        ClassroomNotesMetadata,
        ClassroomSlideExportPhase,
        ClassroomSlideExportProgress,
        ClassroomSlidePdfReceipt;

enum ClassroomStatus { live, replay, noReplay, upcoming, tencentMeeting, other }

enum ClassroomPlaybackKind { teacher, slides, student }

final class ClassroomCatalog {
  const ClassroomCatalog({
    required this.courseId,
    required this.title,
    required this.teachers,
    required this.termName,
    required this.sessions,
  });

  /// 智学北航的课程标识；与课程列表中的 SPOC `kcid` 不同。
  final String courseId;
  final String title, termName;
  final List<String> teachers;
  final List<ClassroomSessionSummary> sessions;
}

final class ClassroomSessionSummary {
  const ClassroomSessionSummary({
    required this.subId,
    required this.title,
    this.week,
    required this.startSecs,
    required this.endSecs,
    required this.room,
    required this.lecturer,
    required this.status,
  });

  final String subId, title, room, lecturer;
  final int? week;
  final int startSecs, endSecs;
  final ClassroomStatus status;
}

final class ClassroomSession {
  const ClassroomSession({
    required this.title,
    required this.startSecs,
    required this.endSecs,
    required this.status,
    required this.sources,
  });

  final String title;
  final int startSecs, endSecs;
  final ClassroomStatus status;
  final List<ClassroomPlaybackSource> sources;
}

final class ClassroomPlaybackSource {
  const ClassroomPlaybackSource({
    required this.kind,
    required this.url,
    this.durationSecs,
    this.timeOffsetSecs,
    this.resourceGuid,
  });

  final ClassroomPlaybackKind kind;
  final String url;
  final int? durationSecs, timeOffsetSecs;
  final String? resourceGuid;
}

final class ClassroomTranscript {
  const ClassroomTranscript({required this.segments});
  final List<ClassroomTranscriptSegment> segments;
}

final class ClassroomTranscriptSegment {
  const ClassroomTranscriptSegment({
    required this.beginMs,
    required this.endMs,
    required this.text,
  });

  final int beginMs, endMs;
  final String text;
}

final class ClassroomSummary {
  const ClassroomSummary({
    this.summary,
    required this.keywords,
    required this.qa,
    required this.chapters,
  });

  final String? summary;
  final List<String> keywords;
  final List<ClassroomQuestion> qa;
  final List<ClassroomChapter> chapters;
}

final class ClassroomQuestion {
  const ClassroomQuestion({
    required this.question,
    required this.answer,
    required this.startMs,
  });

  final String question, answer;
  final int startMs;
}

final class ClassroomChapter {
  const ClassroomChapter({
    required this.startMs,
    required this.endMs,
    required this.headline,
    required this.summary,
  });

  final int startMs, endMs;
  final String headline, summary;
}

final class ClassroomSlides {
  const ClassroomSlides({required this.slides});
  final List<ClassroomSlide> slides;
}

final class ClassroomSlide {
  const ClassroomSlide({
    required this.offsetMs,
    required this.imageUrl,
    required this.thumbUrl,
  });

  final int offsetMs;
  final String imageUrl, thumbUrl;
}

typedef ClassroomRead<T> = ({T data, ConnectionMode route});

/// 页面内发起的课堂在线读取，返回各次读取的实际路线。
abstract interface class ClassroomService {
  Future<ClassroomRead<ClassroomCatalog>> catalog(String kcid);
  Future<ClassroomRead<ClassroomSession>> session(
    String courseId,
    String subId,
  );
  Future<ClassroomRead<ClassroomTranscript>> transcript(
    String subId,
    String resourceGuid,
  );
  Future<ClassroomRead<ClassroomSummary>> summary(
    String subId,
    String resourceGuid,
  );
  Future<ClassroomRead<ClassroomSlides>> slides(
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
