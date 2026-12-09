import 'dart:convert' show jsonEncode;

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
    this.assignmentCompletionOverrides = const {},
  });
  final List<SpocCourse> spocCourses;
  final List<FeatureDetail> spocAssignments;
  final List<FeatureDetail> judgeAssignments;
  final List<FeatureDetail> exams;
  final List<FeatureDetail> grades;
  final Map<CourseHubSource, CourseHubSourceStatus> statuses;
  final List<AgendaEntry> localTodos;
  final Map<(String, String), bool> assignmentCompletionOverrides;
}

SchoolAgendaKey? courseHubAssignmentAgendaKey(
  FeatureId feature,
  FeatureDetail detail,
) => switch ((feature, detail.presentation)) {
  (FeatureId.spoc, SpocAssignmentPresentation p)
      when !p.isDetail && p.assignmentId.trim().isNotEmpty =>
    SchoolAgendaKey(source: 'spoc', upstreamId: p.assignmentId),
  (FeatureId.judge, JudgeAssignmentPresentation p)
      when !p.isDetail &&
          p.courseId.trim().isNotEmpty &&
          p.assignmentId.trim().isNotEmpty =>
    SchoolAgendaKey(
      source: 'judge',
      upstreamId: jsonEncode([p.courseId, p.assignmentId]),
    ),
  _ => null,
};

Future<Map<(String, String), bool>?>
readCourseHubAssignmentCompletionOverrides({
  required AgendaService agendaService,
  FeatureResult? spocData,
  FeatureResult? judgeData,
  required bool Function() isCurrent,
}) async {
  final keys = <(String, String), SchoolAgendaKey>{};
  void collect(FeatureId feature, FeatureResult? res) {
    if (res == null) return;
    for (final detail in res.details) {
      final key = courseHubAssignmentAgendaKey(feature, detail);
      if (key != null) keys[(key.source, key.upstreamId)] = key;
    }
  }

  collect(FeatureId.spoc, spocData);
  collect(FeatureId.judge, judgeData);
  if (keys.isEmpty) return const <(String, String), bool>{};
  final entries = keys.entries.toList(growable: false);
  final overlays = await Future.wait<AgendaOverlay?>([
    for (final entry in entries) agendaService.overlay(entry.value),
  ]);
  if (!isCurrent()) return null;
  final overrides = <(String, String), bool>{};
  for (var i = 0; i < entries.length; i++) {
    final ov = overlays[i];
    if (ov != null && ov.deletedAt == null && ov.value.completionOverride) {
      overrides[entries[i].key] = ov.value.completedAt != null;
    }
  }
  return Map<(String, String), bool>.unmodifiable(overrides);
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
  final all = _collectCourseHubAssignments(
    courses: courses,
    kcid: kcid,
    data: data,
    overrides: schedule.overrides,
    start: start,
    end: end,
    completeDates: completeDates && schedule.judgeLinksAvailable,
  );
  final allLocalTodos = _collectCourseHubLocalTodos(courses, data.localTodos);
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

List<CourseHubAssignment> _collectCourseHubAssignments({
  required Map<String, _Course> courses,
  required Map<String, _Course> kcid,
  required CourseHubSourceData data,
  required Set<String> overrides,
  required DateTime? start,
  required DateTime? end,
  required bool completeDates,
}) {
  final all = <CourseHubAssignment>[];
  void add(FeatureId feature, FeatureDetail detail, _Course? course) {
    final agendaKey = courseHubAssignmentAgendaKey(feature, detail);
    final agendaCompleted = agendaKey == null
        ? null
        : data.assignmentCompletionOverrides[(
            agendaKey.source,
            agendaKey.upstreamId,
          )];
    final item = CourseHubAssignment(
      feature: feature,
      detail: detail,
      courseKey: course?.key,
      courseName: course?.name,
      agendaCompleted: agendaCompleted,
    );
    all.add(item);
    course?.assignments.add(item);
  }

  final spocCoursesPending =
      data.spocCourses.isEmpty &&
      data.statuses[CourseHubSource.spocCourses]?.state !=
          CourseHubSourceState.ready;
  final coursesByName = spocCoursesPending
      ? _uniqueCoursesByName(courses.values)
      : const <String, _Course?>{};
  for (final detail in data.spocAssignments) {
    final item = detail.presentation;
    if (item is SpocAssignmentPresentation && !item.isDetail) {
      final course =
          kcid[item.courseId] ??
          (spocCoursesPending ? coursesByName[_name(item.courseName)] : null);
      add(FeatureId.spoc, detail, course);
    }
  }
  final matches = _matchJudgeCourses(
    courses: courses.values,
    judgeAssignments: data.judgeAssignments,
    overrides: overrides,
    start: start,
    end: end,
    enabled: completeDates,
  );
  for (final detail in data.judgeAssignments) {
    final item = detail.presentation;
    if (item is JudgeAssignmentPresentation && !item.isDetail) {
      add(FeatureId.judge, detail, matches[item.courseId]);
    }
  }
  return all;
}

List<AgendaEntry> _collectCourseHubLocalTodos(
  Map<String, _Course> courses,
  List<AgendaEntry> localTodos,
) {
  final result = <AgendaEntry>[];
  for (final entry in localTodos) {
    final local = entry.local;
    if (local == null ||
        local.content.kind != AgendaKind.task ||
        entry.hidden) {
      continue;
    }
    final courseKey = local.content.courseKey?.trim();
    if (courseKey == null || courseKey.isEmpty) continue;
    result.add(entry);
    courses[courseKey]?.localTodos.add(entry);
  }
  return result;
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
  final byName = _uniqueCoursesByName(courses);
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

Map<String, _Course?> _uniqueCoursesByName(Iterable<_Course> courses) {
  final byName = <String, _Course?>{};
  for (final course in courses) {
    final normalized = _name(course.name);
    if (normalized.isEmpty) continue;
    byName[normalized] = byName.containsKey(normalized) ? null : course;
  }
  return byName;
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
        before.courseName != after.courseName ||
        before.agendaCompleted != after.agendaCompleted)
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
