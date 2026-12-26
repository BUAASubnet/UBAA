import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart' show Widget;
import 'package:ubaa_app/domain.dart';

typedef ClassroomPlayer =
    ClassroomPlayback<Widget, ValueListenable<VideoPlaybackState>>;
typedef ClassroomPlayerCapability =
    ClassroomPlaybackCapability<ClassroomPlayer>;

/// 课堂功能由宿主提供的能力。用 [courses] 的课程标识打开目录，不按课程名查找。
final class SpocClassroomAccess {
  const SpocClassroomAccess({
    required this.service,
    required this.courses,
    required this.openExternal,
    this.playback,
    this.exportSlides,
    this.exportNotes,
  });

  final ClassroomService service;
  final Future<ReadResult<List<SpocCourse>>> Function() courses;
  final Future<void> Function(Uri url) openExternal;
  final ClassroomPlayerCapability? playback;
  final Future<ClassroomSlideExportSession> Function(
    List<ClassroomSlide> slides, {
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  })?
  exportSlides;
  final ClassroomNotesExporter? exportNotes;
}
