import 'package:ubaa_app/domain.dart';

import '../bridge/bridge_exceptions.dart';

typedef ScheduleWidgetCache = ({
  Future<ReadResult<List<Term>>?> Function() readTerms,
  Future<ReadResult<List<Week>>?> Function(String term) readWeeks,
  Future<ReadResult<WeeklySchedule>?> Function(String term, int week) readWeek,
});

/// 只读取当前账号已加密保存的完整课表，不触发在线恢复。
Future<ScheduleWidgetSnapshot> readScheduleWidgetSnapshot({
  required ScheduleWidgetCache cache,
  required String owner,
  required bool Function() isCurrent,
  String agendaTerm = '',
  DateTime? now,
  Future<AgendaQueryResult?> Function(
    List<Week>,
    ConnectionMode?,
    DateTime day,
    DateTime at,
  )?
  queryAgenda,
}) async {
  final buildTime = now ?? DateTime.now();
  final campusAt = campusDate(buildTime);
  final campusDay = agendaDay(campusAt);
  void check() {
    if (!isCurrent()) {
      throw const BackendException(UbaaErrorCode.operationConflict);
    }
  }

  Future<ReadResult<T>?> read<T>(Future<ReadResult<T>?> Function() load) async {
    check();
    final value = await load();
    check();
    final ev = value?.evidence;
    if (value == null ||
        value.partialError != null ||
        ev == null ||
        !ev.complete ||
        ev.accountId != owner) {
      return null;
    }
    return value;
  }

  final terms = await read(cache.readTerms);
  final semesters = <Map<String, Object?>>[];
  List<Week>? currentWeeks;
  ConnectionMode? weekRoute;
  final uniqueTerms = <(String code, String title, bool selected)>[];
  final seen = <String>{};
  for (final term in terms?.data ?? const <Term>[]) {
    if (term.itemCode.isEmpty || !seen.add(term.itemCode)) continue;
    uniqueTerms.add((term.itemCode, term.itemName, term.selected));
  }
  final termWeeksList = uniqueTerms.isEmpty
      ? const <ReadResult<List<Week>>?>[]
      : await Future.wait([
          for (final term in uniqueTerms) read(() => cache.readWeeks(term.$1)),
        ]);
  for (var i = 0; i < uniqueTerms.length; i++) {
    if (uniqueTerms[i].$1 == agendaTerm) {
      currentWeeks = termWeeksList[i]?.data;
      weekRoute = termWeeksList[i]?.resolvedRoute;
      break;
    }
  }
  final selectedTerms = _selectWidgetTerms(
    uniqueTerms: uniqueTerms,
    termWeeksList: termWeeksList,
    campusDay: campusDay,
    agendaTerm: agendaTerm,
  );
  await _readWidgetWeekSchedules(
    readWeek: (term, week) => read(() => cache.readWeek(term, week)),
    selectedTerms: selectedTerms,
    semesters: semesters,
    owner: owner,
  );
  check();
  if (queryAgenda != null && currentWeeks == null && agendaTerm.isNotEmpty) {
    final value = await read(() => cache.readWeeks(agendaTerm));
    currentWeeks = value?.data;
    weekRoute = value?.resolvedRoute;
  }
  AgendaQueryResult? agenda;
  try {
    check();
    agenda = await queryAgenda?.call(
      currentWeeks ?? const <Week>[],
      weekRoute,
      campusDay,
      campusAt,
    );
  } on Object {
    check();
  }
  check();
  return buildWidgetSnapshot(
    owner: owner,
    semesters: semesters,
    now: buildTime,
    term: agendaTerm,
    weeks: currentWeeks ?? const <Week>[],
    agenda: agenda,
  );
}

Future<void> _readWidgetWeekSchedules({
  required Future<ReadResult<WeeklySchedule>?> Function(String term, int week)
  readWeek,
  required List<
    ({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks})
  >
  selectedTerms,
  required List<Map<String, Object?>> semesters,
  required String owner,
}) async {
  final weekReads = <Future<ReadResult<WeeklySchedule>?>>[];
  final slices = <({int start, int length})>[];
  for (final item in selectedTerms) {
    final start = weekReads.length;
    for (final week in item.weeks) {
      weekReads.add(readWeek(item.candidate.code, week.week.serialNumber));
    }
    slices.add((start: start, length: item.weeks.length));
  }
  final schedules = weekReads.isEmpty
      ? const <ReadResult<WeeklySchedule>?>[]
      : await Future.wait(weekReads);
  for (var t = 0; t < selectedTerms.length; t++) {
    final semester = _exportWidgetSemester(
      selectedTerms[t],
      schedules,
      slices[t],
      owner: owner,
    );
    if (semester != null) semesters.add(semester);
  }
}

typedef _ParsedWidgetWeek = ({Week week, DateTime start, DateTime end});

final class _TermWidgetCandidate {
  const _TermWidgetCandidate({
    required this.code,
    required this.title,
    required this.selected,
    required this.fetchedAt,
    required this.allWeeks,
    required this.windowWeeks,
  });

  final String code;
  final String title;
  final bool selected;
  final DateTime fetchedAt;
  final List<_ParsedWidgetWeek> allWeeks;
  final List<_ParsedWidgetWeek> windowWeeks;
}

List<({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks})>
_fallbackWidgetTerm(List<_TermWidgetCandidate> candidates, String agendaTerm) {
  if (candidates.isEmpty) return const [];
  _TermWidgetCandidate chosen = candidates.first;
  if (agendaTerm.isNotEmpty) {
    final byAgenda = candidates.where((c) => c.code == agendaTerm).firstOrNull;
    if (byAgenda != null) {
      chosen = byAgenda;
    } else {
      chosen = _pickLatestOrSelectedTerm(candidates);
    }
  } else {
    chosen = _pickLatestOrSelectedTerm(candidates);
  }
  final first = chosen.allWeeks.first, last = chosen.allWeeks.last;
  return [
    (
      candidate: chosen,
      weeks: identical(first, last) ? [first] : [first, last],
    ),
  ];
}

_TermWidgetCandidate _pickLatestOrSelectedTerm(
  List<_TermWidgetCandidate> candidates,
) {
  final bySelected = candidates.where((c) => c.selected).firstOrNull;
  if (bySelected != null) return bySelected;
  var latest = candidates.first;
  for (final candidate in candidates.skip(1)) {
    if (candidate.allWeeks.first.start.isAfter(latest.allWeeks.first.start)) {
      latest = candidate;
    }
  }
  return latest;
}

List<({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks})>
_selectWidgetTerms({
  required List<(String code, String title, bool selected)> uniqueTerms,
  required List<ReadResult<List<Week>>?> termWeeksList,
  required DateTime campusDay,
  required String agendaTerm,
}) {
  final windowEnd = campusDay.add(const Duration(days: 13));
  final candidates = <_TermWidgetCandidate>[];
  final overlapping = <_TermWidgetCandidate>[];
  for (var i = 0; i < uniqueTerms.length; i++) {
    final (code, title, selected) = uniqueTerms[i];
    final weeks = termWeeksList[i];
    if (weeks == null || weeks.data.isEmpty || weeks.data.length > 80) {
      continue;
    }
    final parsed = _parseWidgetWeeks(code, weeks.data);
    if (parsed == null || parsed.isEmpty) continue;
    final matched = [
      for (final item in parsed)
        if (!item.end.isBefore(campusDay) && !item.start.isAfter(windowEnd))
          item,
    ];
    final candidate = _TermWidgetCandidate(
      code: code,
      title: title,
      selected: selected,
      fetchedAt: weeks.evidence!.fetchedAt,
      allWeeks: parsed,
      windowWeeks: matched,
    );
    candidates.add(candidate);
    if (matched.isNotEmpty) overlapping.add(candidate);
  }
  return overlapping.isNotEmpty
      ? [for (final c in overlapping) (candidate: c, weeks: c.windowWeeks)]
      : _fallbackWidgetTerm(candidates, agendaTerm);
}

List<_ParsedWidgetWeek>? _parseWidgetWeeks(String code, List<Week> weeks) {
  final parsed = <_ParsedWidgetWeek>[];
  final numbers = <int>{};
  for (final week in weeks) {
    final start = _date(week.startDate), end = _date(week.endDate);
    if (week.serialNumber < 1 ||
        !numbers.add(week.serialNumber) ||
        week.term != code ||
        start == null ||
        end == null ||
        start.weekday != DateTime.monday ||
        end.difference(start).inDays != 6) {
      return null;
    }
    parsed.add((week: week, start: start, end: end));
  }
  return parsed;
}

Map<String, Object?>? _exportWidgetSemester(
  ({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks}) item,
  List<ReadResult<WeeklySchedule>?> schedules,
  ({int start, int length}) slice, {
  required String owner,
}) {
  final exported = <Map<String, Object?>>[];
  for (var w = 0; w < slice.length; w++) {
    final parsed = item.weeks[w];
    final schedule = schedules[slice.start + w];
    if (schedule == null) continue;
    final arranged = schedule.data.arrangedList;
    if (arranged.length > 512) return null;
    final courses = <Map<String, Object?>>[];
    final validCourses = <CourseClass>[];
    for (final course in arranged) {
      if (course.dayOfWeek == null ||
          course.dayOfWeek! < 1 ||
          course.dayOfWeek! > 7) {
        continue;
      }
      validCourses.add(course);
      courses.add({
        'name': course.courseName,
        'day': course.dayOfWeek,
        'begin': course.beginSection,
        'end': course.endSection,
        'startTime': course.beginTime,
        'endTime': course.endTime,
        'place': course.placeName,
        'weeksAndTeachers': course.weeksAndTeachers,
      });
    }
    final times = scheduleSectionTimes(
      courses: validCourses,
      explicit: schedule.data.sectionTimes,
      code: schedule.data.code,
    );
    exported.add({
      'number': parsed.week.serialNumber,
      'link': widgetLink(
        schedule.evidence?.accountId ?? owner,
        'schedule',
        scheduleWeek: (
          term: item.candidate.code,
          number: parsed.week.serialNumber,
        ),
      ),
      'name': parsed.week.name,
      'start': _day(parsed.start),
      'end': _day(parsed.end),
      'courses': courses,
      'times': [
        for (final time in times)
          {'section': time.section, 'start': time.start, 'end': time.end},
      ],
    });
  }
  if (exported.isEmpty) return null;
  return {
    'term': item.candidate.code,
    'name': item.candidate.title,
    'updatedAt': item.candidate.fetchedAt.toUtc().toIso8601String(),
    'weeks': exported,
  };
}

DateTime? _date(String raw) {
  final value = raw.trim().split(RegExp('[ T]')).first;
  final match = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$').firstMatch(value);
  if (match == null) return null;
  final date = DateTime.utc(
    int.parse(match[1]!),
    int.parse(match[2]!),
    int.parse(match[3]!),
  );
  return _day(date) == value ? date : null;
}

String _day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
