import 'package:ubaa_bindings/ubaa_bindings.dart'
    show ActionEligibility, SigninClass;

import '../../store/read_result.dart';
import '../../store/slot_state.dart';
import '../../write/actions.dart';
import '../data_evidence.dart';
import '../schedule/home.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        SigninAttendanceCourses,
        SigninAttendanceRecord,
        SigninClass,
        SigninCourse,
        SigninCourseAttendance,
        SigninTerm;

extension SigninClassWriteX on SigninClass {
  String? get normalizedSigninTarget {
    final trimmed = signinTarget?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  SigninPerformAction? performAction({required bool writesEnabled}) {
    if (!writesEnabled) return null;
    final target = normalizedSigninTarget;
    if (target == null || signinEligibility != ActionEligibility.allowed) {
      return null;
    }
    return SigninPerformAction(
      scheduleId: target,
      eligibility: signinEligibility,
    );
  }
}

enum SigninPhase {
  upcoming,
  open,
  ended,
  unknown,
  completed,
  completedOpen;

  bool get isCompleted => this == completed || this == completedOpen;
  bool get canOpenQr => this == open || this == completedOpen;
}

/// 依据校园墙上时间判断二维码是否开放，不授予学校写入资格。
SigninPhase signinPhase(SigninClass course, DateTime campusNow) {
  final completed = course.signStatus == 1;
  if (!completed && course.signStatus != 0) return SigninPhase.unknown;
  final start = _parseCampusTime(course.classBeginTime, campusNow);
  final end = _parseCampusTime(course.classEndTime, campusNow);
  if (start == null || end == null || end.isBefore(start)) {
    return completed ? SigninPhase.completed : SigninPhase.unknown;
  }
  if (campusNow.isAfter(end)) {
    return completed ? SigninPhase.completed : SigninPhase.ended;
  }
  if (course.normalizedSigninTarget == null) {
    return completed ? SigninPhase.completed : SigninPhase.unknown;
  }
  if (campusNow.isBefore(start.subtract(const Duration(minutes: 10)))) {
    return completed ? SigninPhase.completed : SigninPhase.upcoming;
  }
  return completed ? SigninPhase.completedOpen : SigninPhase.open;
}

/// 只从同日成功的在线快照取得签到课程，不使用缓存编号重建目标。
SigninClass? freshSigninClass(
  SlotState<ReadResult<List<SigninClass>>>? source, {
  required String? courseId,
  required String date,
}) {
  if (courseId == null || source == null) return null;
  final result = source.data;
  if (result == null ||
      result.resolvedRoute == null ||
      source.stale ||
      source.isBusy ||
      source.issue != null ||
      result.partialError != null ||
      result.evidence?.origin == DataOrigin.persisted ||
      result.evidence?.complete == false) {
    return null;
  }
  final updatedAt = source.updatedAt ?? result.evidence?.fetchedAt;
  final scopeDate =
      result.evidence?.scopeDate ??
      (updatedAt == null ? null : homeDateKey(homeCampusTime(updatedAt)));
  if (scopeDate != null && scopeDate != date) return null;
  final matches = result.data
      .where((course) => course.courseId == courseId)
      .toList(growable: false);
  return matches.length == 1 ? matches.single : null;
}

final _campusTime = RegExp(
  r'^(?:(\d{4}-\d{2}-\d{2})[ T])?(\d{1,2}):(\d{2})(?::(\d{2})(?:\.(\d{1,9}))?)?$',
);

DateTime? _parseCampusTime(String raw, DateTime day) {
  final match = _campusTime.firstMatch(raw.trim());
  if (match == null) return null;
  final date = match[1] == null ? day : homeParseDate(match[1]!);
  final hour = int.parse(match[2]!);
  final minute = int.parse(match[3]!);
  final second = int.parse(match[4] ?? '0');
  if (date == null || hour > 23 || minute > 59 || second > 59) return null;
  final micros = int.parse((match[5] ?? '').padRight(6, '0').substring(0, 6));
  final makeTime = day.isUtc ? DateTime.utc : DateTime.new;
  return makeTime(
    date.year,
    date.month,
    date.day,
    hour,
    minute,
    second,
  ).add(Duration(microseconds: micros));
}
