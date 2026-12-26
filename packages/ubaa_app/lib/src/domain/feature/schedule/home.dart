import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeTodaySchedule, TodayClass, Week, WeeklySchedule;

import '../../common/error.dart';
import '../../store/read_result.dart';

/// 将绝对时刻转换为校园墙上时间，所有日历比较使用相同分量。
DateTime homeCampusTime(DateTime instant) {
  final value = instant.toUtc().add(const Duration(hours: 8));
  return DateTime(
    value.year,
    value.month,
    value.day,
    value.hour,
    value.minute,
    value.second,
  );
}

String homeDateKey(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

DateTime? homeParseDate(String raw) {
  final match = RegExp(
    r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T].*)?$',
  ).firstMatch(raw.trim());
  if (match == null) return null;
  final y = int.parse(match[1]!),
      m = int.parse(match[2]!),
      d = int.parse(match[3]!);
  final date = DateTime(y, m, d);
  return date.year == y && date.month == m && date.day == d ? date : null;
}

Week? homeWeekOn(Iterable<Week> weeks, DateTime day, {String? term}) {
  final date = DateTime(day.year, day.month, day.day);
  final matches = weeks.where((week) {
    final start = homeParseDate(week.startDate),
        end = homeParseDate(week.endDate);
    return week.serialNumber > 0 &&
        week.term.isNotEmpty &&
        (term == null || week.term == term) &&
        start != null &&
        end != null &&
        !end.isBefore(start) &&
        !date.isBefore(start) &&
        !date.isAfter(end);
  }).toList();
  return matches.length == 1 ? matches.single : null;
}

({DateTime start, DateTime end})? homeCoursePeriod(String? time, DateTime day) {
  final match = RegExp(
    r'^(\d{1,2}):(\d{2})(?::(\d{2}))?\s*[-–—]\s*(\d{1,2}):(\d{2})(?::(\d{2}))?$',
  ).firstMatch(time?.trim() ?? '');
  if (match == null) return null;
  final values = [for (var i = 1; i <= 6; i++) int.parse(match[i] ?? '0')];
  if (values[0] > 23 ||
      values[3] > 23 ||
      values[1] > 59 ||
      values[2] > 59 ||
      values[4] > 59 ||
      values[5] > 59) {
    return null;
  }
  final start = DateTime(
    day.year,
    day.month,
    day.day,
    values[0],
    values[1],
    values[2],
  );
  final end = DateTime(
    day.year,
    day.month,
    day.day,
    values[3],
    values[4],
    values[5],
  );
  return end.isAfter(start) ? (start: start, end: end) : null;
}

String homeCourseStatus(TodayClass course, DateTime day, DateTime now) {
  final period = homeCoursePeriod(course.time, day);
  if (period == null) return '时间待定';
  if (now.isBefore(period.start)) return '未开始';
  return now.isBefore(period.end) ? '进行中' : '已结束';
}

bool homeCoursesFinished(
  List<TodayClass> courses,
  DateTime day,
  DateTime now,
) =>
    courses.isNotEmpty &&
    courses.every((course) {
      final period = homeCoursePeriod(course.time, day);
      return period != null && !now.isBefore(period.end);
    });

ReadResult<BridgeTodaySchedule> homeProjectScheduleDay(
  ReadResult<WeeklySchedule> weekly,
  Week week,
  DateTime date,
) {
  final dateKey = homeDateKey(date);
  if (weekly.data.arrangedList.any(
    (course) =>
        course.dayOfWeek == null ||
        course.dayOfWeek! < 1 ||
        course.dayOfWeek! > 7,
  )) {
    return ReadResult<BridgeTodaySchedule>(
      data: BridgeTodaySchedule(classes: const <TodayClass>[], date: dateKey),
      evidence: weekly.evidence,
      resolvedRoute: weekly.resolvedRoute,
      partialError: const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '课表暂不可用',
        message: '课程日期信息不完整',
        retryable: true,
      ),
    );
  }
  final classes = <TodayClass>[
    for (final course in weekly.data.arrangedList)
      if (course.dayOfWeek == date.weekday)
        TodayClass(
          bizName: course.courseName,
          place: course.placeName,
          time: course.beginTime == null && course.endTime == null
              ? null
              : '${course.beginTime ?? '待定'}–${course.endTime ?? '待定'}',
        ),
  ];
  return ReadResult<BridgeTodaySchedule>(
    data: BridgeTodaySchedule(classes: classes, date: dateKey),
    evidence: weekly.evidence,
    resolvedRoute: weekly.resolvedRoute,
  );
}
