import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../write_callbacks.dart'
    show SigninCourseQrFetcher, SigninStatusChecker;
import '../agenda/format.dart' show AgendaAccess;
import '../coursework/signin_qr_sheet.dart' show SigninQrImageSaver;
import '../coursework/spoc_classroom_access.dart';
import '../coursework/spoc_files_access.dart';
import 'pages.dart';

final class CourseHubCallbacks {
  const CourseHubCallbacks({
    required this.onOpenAssignment,
    required this.onOpenFeature,
    this.onRefresh,
    this.onSetJudgeLink,
    this.classroomAccess,
    this.filesAccess,
    this.onFetchSigninQr,
    this.onSaveSigninQr,
    this.onCheckSigninStatus,
    this.agendaAccess,
    this.courseHub,
  });

  final ValueChanged<FeatureNavigationTarget> onOpenAssignment;
  final ValueChanged<FeatureId> onOpenFeature;
  final Future<void> Function()? onRefresh;
  final SetJudgeLink? onSetJudgeLink;
  final SpocClassroomAccess? classroomAccess;
  final SpocFilesAccess? filesAccess;
  final SigninCourseQrFetcher? onFetchSigninQr;
  final SigninQrImageSaver? onSaveSigninQr;
  final SigninStatusChecker? onCheckSigninStatus;
  final AgendaAccess? agendaAccess;
  final ValueListenable<CourseHubSnapshot>? courseHub;
}

enum CourseHubPage {
  course('课程主页'),
  assignments('全部作业'),
  sources('按来源浏览');

  const CourseHubPage(this.title);
  final String title;

  String pageTitle(CourseHubSnapshot? snapshot, String? courseKey) {
    if (this == course) {
      for (final item in snapshot?.courses ?? const <CourseHubCourse>[]) {
        if (item.key == courseKey) return item.name;
      }
    }
    return title;
  }

  Widget build(
    CourseHubSnapshot snapshot, {
    required String? courseKey,
    required String? term,
    required CourseHubCallbacks callbacks,
  }) => switch (this) {
    course when courseKey == null || term != snapshot.termCode => const Center(
      child: Text('课程所属学期已变化'),
    ),
    course => CourseHubCoursePage(
      courseKey: courseKey!,
      snapshot: snapshot,
      onOpenAssignment: callbacks.onOpenAssignment,
      onOpenFeature: callbacks.onOpenFeature,
      onRefresh: callbacks.onRefresh,
      onSetJudgeLink: callbacks.onSetJudgeLink,
      classroomAccess: callbacks.classroomAccess,
      filesAccess: callbacks.filesAccess,
      onFetchSigninQr: callbacks.onFetchSigninQr,
      onSaveSigninQr: callbacks.onSaveSigninQr,
      onCheckSigninStatus: callbacks.onCheckSigninStatus,
      agendaAccess: callbacks.agendaAccess,
      courseHub: callbacks.courseHub,
    ),
    assignments => CourseHubAssignmentsPage(
      snapshot: snapshot,
      onOpenAssignment: callbacks.onOpenAssignment,
      onRefresh: callbacks.onRefresh,
      agendaAccess: callbacks.agendaAccess,
      courseHub: callbacks.courseHub,
    ),
    sources => CourseHubSourcesPage(
      snapshot: snapshot,
      onOpenFeature: callbacks.onOpenFeature,
    ),
  };
}
