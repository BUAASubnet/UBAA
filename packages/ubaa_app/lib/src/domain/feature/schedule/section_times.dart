import 'package:ubaa_bindings/ubaa_bindings.dart'
    show CourseClass, SectionTime, Week, WeeklySchedule;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeCourseHubWeek,
        BridgeTodaySchedule,
        CourseClass,
        SectionTime,
        TodayClass,
        Week,
        WeeklySchedule;

DateTime? _parseWeekDate(String raw) {
  final match = RegExp(
    r'(\d{4})\D+(\d{1,2})\D+(\d{1,2})',
  ).firstMatch(raw.trim());
  if (match == null) return null;
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  final parsed = DateTime.utc(year, month, day);
  return parsed.year == year && parsed.month == month && parsed.day == day
      ? parsed
      : null;
}

extension WeekDisplayX on Week {
  /// 沿冻结旧版只用本周真实起止日期；UTC日历运算避免夏令时跨日偏移。
  List<String?> get headerDateLabels {
    final start =
        _parseWeekDate(startDate) ??
        _parseWeekDate(endDate)?.subtract(const Duration(days: 6));
    if (start == null) return List.unmodifiable(List<String?>.filled(7, null));
    return List.unmodifiable(
      List.generate(7, (index) {
        final date = start.add(Duration(days: index));
        return '${date.month}-${date.day}';
      }),
    );
  }
}

extension CourseClassDisplayX on CourseClass {
  bool get isScheduled =>
      dayOfWeek != null &&
      dayOfWeek! >= 1 &&
      dayOfWeek! <= 7 &&
      beginSection != null &&
      beginSection! > 0 &&
      endSection != null &&
      endSection! >= beginSection!;

  Iterable<String> get searchValues => <String?>[
    courseName,
    courseCode,
    courseSerialNo,
    credit,
    beginTime,
    endTime,
    beginSection?.toString(),
    endSection?.toString(),
    dayOfWeek?.toString(),
    placeName,
    weeksAndTeachers,
    teachingTarget,
  ].whereType<String>();
}

extension WeeklyScheduleDisplayX on WeeklySchedule {
  List<SectionTime> get resolvedSectionTimes => scheduleSectionTimes(
    courses: arrangedList,
    explicit: sectionTimes,
    code: code,
  );
}

/// 第 1–14 节固定使用学校校历作息（2026—2027 学年），不随周次、接口作息或
/// 课程时间变化；超出校历的节次才按接口作息或课程边界补齐。
List<SectionTime> scheduleSectionTimes({
  required Iterable<CourseClass> courses,
  List<SectionTime> explicit = const [],
  String? code,
}) {
  const standard = [
    ('08:00', '08:45'),
    ('08:50', '09:35'),
    ('09:50', '10:35'),
    ('10:40', '11:25'),
    ('11:30', '12:15'),
    ('14:00', '14:45'),
    ('14:50', '15:35'),
    ('15:50', '16:35'),
    ('16:40', '17:25'),
    ('17:30', '18:15'),
    ('19:00', '19:45'),
    ('19:50', '20:35'),
    ('20:40', '21:25'),
    ('21:30', '22:15'),
  ];
  final times = explicit;
  var count = standard.length;
  for (final time in times) {
    if (time.section > count) count = time.section;
  }
  for (final course in courses) {
    if ((course.endSection ?? 0) > count) count = course.endSection!;
  }
  String? single(Iterable<String?> values) {
    final unique = values.whereType<String>().toSet();
    return unique.length == 1 ? unique.single : null;
  }

  String? boundary(
    Iterable<String?> known,
    Iterable<String?> observed,
    String? fallback,
  ) {
    final values = known.whereType<String>().toList();
    if (values.isNotEmpty) return single(values);
    final courseValues = observed.whereType<String>().toList();
    return courseValues.isEmpty ? fallback : single(courseValues);
  }

  return List.unmodifiable(
    List.generate(count, (index) {
      final section = index + 1;
      if (index < standard.length) {
        return SectionTime(
          section: section,
          start: standard[index].$1,
          end: standard[index].$2,
        );
      }
      final known = times.where((t) => t.section == section).toList();
      return SectionTime(
        section: section,
        start: boundary(
          known.map((t) => t.start),
          courses
              .where((c) => c.beginSection == section)
              .map((c) => c.beginTime),
          null,
        ),
        end: boundary(
          known.map((t) => t.end),
          courses.where((c) => c.endSection == section).map((c) => c.endTime),
          null,
        ),
      );
    }),
  );
}
