import 'package:flutter/foundation.dart' show listEquals;
import 'package:ubaa_domain/ubaa_domain.dart';

final _courseHubWhitespacePattern = RegExp(r'\s+', unicode: true);
final _courseHubTimeZonePattern = RegExp(r'(Z|[+-]\d\d:?\d\d)$');
final _courseHubSingleHourPattern = RegExp(r'^(\d):');

String _name(String name) => name
    .replaceAll('（', '(')
    .replaceAll('）', ')')
    .replaceAll(_courseHubWhitespacePattern, '');

DateTime? _instant(String? text) {
  if (text == null ||
      text.length < 10 ||
      homeParseDate(text.substring(0, 10)) == null)
    return null;
  final value = text.length == 10 ? '${text}T00:00:00' : text;
  return DateTime.tryParse(
    _courseHubTimeZonePattern.hasMatch(value) ? value : '$value+08:00',
  )?.toUtc();
}

typedef _SlotKey = (int?, int?, int?, String?, String);

final class _Course {
  _Course(this.key, this.name, this.code);
  final String key, name;
  final String? code;
  String? credit;
  final teachers = <String>{};
  final slots = <_SlotKey, FeatureDetail>{};
  final spoc = <SpocCourse>[];
  final links = <CourseHubJudgeLink>[];
  final assignments = <CourseHubAssignment>[];
  final localTodos = <AgendaEntry>[];
  final exams = <FeatureDetail>[], grades = <FeatureDetail>[];
  CourseHubNextClass? next;
  (int, int) first = (9, 999);
  CourseHubCourse freeze() => CourseHubCourse(
    key: key,
    name: name,
    courseCode: code,
    credit: credit,
    teachers: List.unmodifiable(teachers),
    slots: List.unmodifiable(slots.values),
    nextClass: next,
    spocCourses: List.unmodifiable(spoc),
    judgeLinks: List.unmodifiable(links),
    assignments: List.unmodifiable(assignments),
    exams: List.unmodifiable(exams),
    grades: List.unmodifiable(grades),
    localTodos: List.unmodifiable(localTodos),
  );
}

final class CourseHubScheduleData {
  const CourseHubScheduleData({
    this.weeks = const [],
    this.overrides = const {},
    this.judgeLinksAvailable = true,
  });
  final List<CourseHubWeek> weeks;
  final Set<String> overrides;
  final bool judgeLinksAvailable;
}

final class CourseHubSourceData {
  const CourseHubSourceData({
    this.spocCourses = const [],
    this.spocAssignments = const [],
    this.judgeAssignments = const [],
    this.exams = const [],
    this.grades = const [],
    this.statuses = const {},
    this.localTodos = const [],
  });
  final List<SpocCourse> spocCourses;
  final List<FeatureDetail> spocAssignments;
  final List<FeatureDetail> judgeAssignments;
  final List<FeatureDetail> exams;
  final List<FeatureDetail> grades;
  final Map<CourseHubSource, CourseHubSourceStatus> statuses;
  final List<AgendaEntry> localTodos;
}

CourseHubSnapshot buildCourseHub({
  String? termCode,
  String? termName,
  required bool? graduate,
  required DateTime now,
  CourseHubScheduleData schedule = const CourseHubScheduleData(),
  CourseHubSourceData data = const CourseHubSourceData(),
}) {
  final courses = <String, _Course>{};
  final kcid = <String, _Course>{};
  final (:start, :end, :completeDates) = _collectScheduleCourses(
    courses: courses,
    weeks: schedule.weeks,
    graduate: graduate,
    termCode: termCode,
    now: now,
  );
  for (final entry in data.spocCourses) {
    final code = entry.courseCode;
    final key = (code == null || code.isEmpty)
        ? 'kcid:${entry.courseId}'
        : 'code:$code';
    final course = courses.putIfAbsent(
      key,
      () => _Course(key, entry.name, code),
    );
    course.spoc.add(entry);
    if (entry.teacher case final teacher? when teacher.isNotEmpty)
      course.teachers.add(teacher);
    kcid[entry.courseId] = course;
  }
  final all = <CourseHubAssignment>[];
  void add(FeatureId feature, FeatureDetail detail, _Course? course) {
    final item = CourseHubAssignment(
      feature: feature,
      detail: detail,
      courseKey: course?.key,
      courseName: course?.name,
    );
    all.add(item);
    course?.assignments.add(item);
  }

  for (final detail in data.spocAssignments) {
    final item = detail.presentation;
    if (item is SpocAssignmentPresentation && !item.isDetail)
      add(FeatureId.spoc, detail, kcid[item.courseId]);
  }
  final matches = _matchJudgeCourses(
    courses: courses.values,
    judgeAssignments: data.judgeAssignments,
    overrides: schedule.overrides,
    start: start,
    end: end,
    enabled: completeDates && schedule.judgeLinksAvailable,
  );
  for (final detail in data.judgeAssignments) {
    final item = detail.presentation;
    if (item is JudgeAssignmentPresentation && !item.isDetail)
      add(FeatureId.judge, detail, matches[item.courseId]);
  }
  final allLocalTodos = <AgendaEntry>[];
  for (final entry in data.localTodos) {
    final local = entry.local;
    if (local == null ||
        local.content.kind != AgendaKind.task ||
        entry.hidden) {
      continue;
    }
    final courseKey = local.content.courseKey?.trim();
    if (courseKey == null || courseKey.isEmpty) continue;
    allLocalTodos.add(entry);
    courses[courseKey]?.localTodos.add(entry);
  }
  _attachTermExamsAndGrades(
    courses: courses,
    graduate: graduate,
    termCode: termCode,
    exams: data.exams,
    grades: data.grades,
  );
  final ordered = courses.values.toList()..sort(_compareCourses);
  return CourseHubSnapshot(
    termCode: termCode,
    termName: termName,
    graduate: graduate,
    courses: List.unmodifiable(ordered.map((course) => course.freeze())),
    allAssignments: List.unmodifiable(all),
    allLocalTodos: List.unmodifiable(allLocalTodos),
    sources: Map.unmodifiable({
      for (final source in CourseHubSource.values)
        source:
            data.statuses[source] ??
            const CourseHubSourceStatus(CourseHubSourceState.notLoaded),
    }),
  );
}

({DateTime? start, DateTime? end, bool completeDates}) _collectScheduleCourses({
  required Map<String, _Course> courses,
  required List<CourseHubWeek> weeks,
  required bool? graduate,
  required String? termCode,
  required DateTime now,
}) {
  DateTime? start, end;
  var completeDates = true;
  if (graduate != false || termCode == null || termCode.isEmpty) {
    return (start: start, end: end, completeDates: completeDates);
  }
  for (final week in weeks) {
    final begin = _instant(week.startDate),
        finish = _instant(week.endDate)?.add(const Duration(days: 1));
    if (begin == null || finish == null || !finish.isAfter(begin)) {
      completeDates = false;
      continue;
    }
    if (start == null || begin.isBefore(start)) start = begin;
    if (end == null || finish.isAfter(end)) end = finish;
    for (final detail in week.slots) {
      final slot = detail.presentation;
      if (slot is! ScheduleCoursePresentation || slot.courseCode.isEmpty)
        continue;
      final key = 'code:${slot.courseCode}';
      final course = courses.putIfAbsent(
        key,
        () => _Course(key, detail.title, slot.courseCode),
      );
      course.credit ??= slot.credit;
      course.slots.putIfAbsent((
        slot.dayOfWeek,
        slot.beginSection,
        slot.endSection,
        slot.place,
        slot.weeksAndTeachers?.trim() ?? '',
      ), () => detail);
      final day = slot.dayOfWeek, section = slot.beginSection ?? 999;
      if (day == null || day < 1 || day > 7) continue;
      if (day < course.first.$1 ||
          (day == course.first.$1 && section < course.first.$2))
        course.first = (day, section);
      if (!finish.add(const Duration(days: 1)).isAfter(now)) continue;
      final occurrence = begin.add(
        Duration(days: (day - campusDate(begin).weekday) % 7),
      );
      if (!occurrence.isBefore(finish)) continue;
      final date = agendaDate(campusDate(occurrence));
      DateTime? at(String? time) => time == null
          ? null
          : _instant(
              '$date ${time.replaceFirstMapped(_courseHubSingleHourPattern, (match) => '0${match[1]}:')}',
            );
      final opening = at(slot.beginTime);
      if (opening != null &&
          opening.isAfter(now) &&
          (course.next == null || opening.isBefore(course.next!.start))) {
        course.next = (
          start: opening,
          end: at(slot.endTime),
          place: slot.place,
          beginSection: slot.beginSection,
          endSection: slot.endSection,
        );
      }
    }
  }
  return (start: start, end: end, completeDates: completeDates);
}

void _attachTermExamsAndGrades({
  required Map<String, _Course> courses,
  required bool? graduate,
  required String? termCode,
  required List<FeatureDetail> exams,
  required List<FeatureDetail> grades,
}) {
  if (graduate != false || termCode == null || termCode.isEmpty) return;
  for (final detail in exams) {
    final exam = detail.presentation;
    if (exam is ExamPresentation &&
        exam.requestTerm == termCode &&
        exam.courseNo != null)
      courses['code:${exam.courseNo}']?.exams.add(detail);
  }
  for (final detail in grades) {
    final grade = detail.presentation;
    if (grade is GradePresentation &&
        grade.termCode == termCode &&
        grade.courseCode != null)
      courses['code:${grade.courseCode}']?.grades.add(detail);
  }
}

int _compareCourses(_Course left, _Course right) {
  for (final delta in [
    right.slots.isNotEmpty.index - left.slots.isNotEmpty.index,
    left.first.$1 - right.first.$1,
    left.first.$2 - right.first.$2,
    left.name.compareTo(right.name),
  ]) {
    if (delta != 0) return delta;
  }
  return left.key.compareTo(right.key);
}

Map<String, _Course> _matchJudgeCourses({
  required Iterable<_Course> courses,
  required List<FeatureDetail> judgeAssignments,
  required Set<String> overrides,
  required DateTime? start,
  required DateTime? end,
  required bool enabled,
}) {
  final matches = <String, _Course>{};
  if (!enabled || start == null || end == null) return matches;
  final eligible = <String, String>{};
  bool inTerm(String? raw) {
    final instant = _instant(raw);
    return instant != null && !instant.isBefore(start) && instant.isBefore(end);
  }

  for (final detail in judgeAssignments) {
    final item = detail.presentation;
    if (item is JudgeAssignmentPresentation &&
        !item.isDetail &&
        item.courseId.isNotEmpty &&
        (inTerm(item.startTime) || inTerm(item.dueTime))) {
      eligible[item.courseId] = item.courseName;
    }
  }
  final byName = <String, _Course?>{};
  for (final course in courses) {
    final normalized = _name(course.name);
    if (normalized.isEmpty) continue;
    byName[normalized] = byName.containsKey(normalized) ? null : course;
  }
  for (final entry in eligible.entries) {
    final name = _name(entry.value);
    if (name.isEmpty) continue;
    final course = byName[name];
    if (course == null) continue;
    final linked = !overrides.contains(entry.key);
    course.links.add((
      judgeCourseId: entry.key,
      name: entry.value,
      linked: linked,
    ));
    if (linked) matches[entry.key] = course;
  }
  return matches;
}

extension on bool {
  int get index => this ? 1 : 0;
}

bool courseHubSameContent(CourseHubSnapshot previous, CourseHubSnapshot next) {
  if (previous.termCode != next.termCode ||
      previous.termName != next.termName ||
      previous.graduate != next.graduate ||
      previous.courses.length != next.courses.length)
    return false;
  for (final source in CourseHubSource.values) {
    final before = previous.sources[source], after = next.sources[source];
    if (before?.state != after?.state || before?.error != after?.error)
      return false;
  }
  if (previous.allAssignments.length != next.allAssignments.length)
    return false;
  if (!_sameLocalTodos(previous.allLocalTodos, next.allLocalTodos)) {
    return false;
  }
  for (final (index, after) in next.allAssignments.indexed) {
    final before = previous.allAssignments[index];
    if (before.detail != after.detail ||
        before.feature != after.feature ||
        before.courseKey != after.courseKey ||
        before.courseName != after.courseName)
      return false;
  }
  for (final (index, after) in next.courses.indexed) {
    final before = previous.courses[index];
    if (before.key != after.key ||
        before.name != after.name ||
        before.credit != after.credit ||
        before.courseCode != after.courseCode ||
        before.nextClass != after.nextClass ||
        !listEquals(before.teachers, after.teachers) ||
        !listEquals(before.slots, after.slots) ||
        !listEquals(before.spocCourses, after.spocCourses) ||
        !listEquals(before.judgeLinks, after.judgeLinks) ||
        !listEquals(before.exams, after.exams) ||
        !listEquals(before.grades, after.grades) ||
        !_sameLocalTodos(before.localTodos, after.localTodos))
      return false;
  }
  return true;
}

bool _sameLocalTodos(List<AgendaEntry> a, List<AgendaEntry> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    final lx = x.local, ly = y.local;
    if (lx == null || ly == null) {
      if (lx != ly) return false;
      continue;
    }
    final cx = lx.content, cy = ly.content;
    if (lx.itemId != ly.itemId ||
        lx.recurrenceId != ly.recurrenceId ||
        x.completed != y.completed ||
        x.hidden != y.hidden ||
        x.note != y.note ||
        lx.completedAt?.rfc3339 != ly.completedAt?.rfc3339 ||
        lx.overridden != ly.overridden ||
        cx.title != cy.title ||
        cx.due?.rfc3339 != cy.due?.rfc3339 ||
        cx.location != cy.location ||
        cx.notes != cy.notes ||
        cx.color != cy.color ||
        cx.courseKey != cy.courseKey ||
        cx.courseName != cy.courseName) {
      return false;
    }
  }
  return true;
}
