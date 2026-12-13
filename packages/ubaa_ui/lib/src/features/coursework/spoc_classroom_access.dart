import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart' show Widget;
import 'package:ubaa_domain/ubaa_domain.dart';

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
    RecordingStudyService? study,
    this.studyBinding,
    this.localOcr,
    this.exportSlides,
  }) : _study = study;

  final ClassroomService service;
  final RecordingStudyService? _study;
  final ValueListenable<RecordingStudyService?>? studyBinding;
  RecordingStudyService? get study =>
      studyBinding == null ? _study : studyBinding!.value;
  final Future<String> Function(Uint8List)? localOcr;
  final Future<SpocRead<List<SpocCourse>>> Function() courses;
  final Future<void> Function(Uri url) openExternal;
  final ClassroomPlayerCapability? playback;
  final Future<ClassroomSlideExportSession> Function(
    List<ClassroomSlide> slides, {
    void Function(ClassroomSlideExportProgress progress)? onProgress,
  })?
  exportSlides;
}
