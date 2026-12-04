import 'package:ubaa_domain/ubaa_domain.dart';

import '../contracts/backend.dart';
import '../contracts/offline.dart';

/// 只读取当前账号已加密保存的完整课表，不触发在线恢复。
Future<ScheduleWidgetSnapshot> readScheduleWidgetSnapshot({
  required OfflineQueryBackend backend,
  required String owner,
  required RoutePolicy policy,
  required bool Function() isCurrent,
  String agendaTerm = '',
  DateTime? now,
  Future<AgendaQueryResult?> Function(
    List<WeekPresentation>,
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
    if (!isCurrent())
      throw const BackendException(UbaaErrorCode.operationConflict);
  }

  Future<CachedFeatureProjection?> read(FeatureQuery query) async {
    check();
    final result = await backend.readCachedQuery(
      FeatureId.schedule,
      query,
      policy,
    );
    check();
    final value = result.projection;
    if (value == null ||
        !value.complete ||
        value.accountId != owner ||
        value.feature != FeatureId.schedule ||
        !value.readContext.hasSameQuery(query))
      return null;
    return value;
  }

  final terms = await read(
    const FeatureQuery(view: FeatureQueryView.scheduleTerms),
  );
  final semesters = <Map<String, Object?>>[];
  List<WeekPresentation>? currentWeeks;
  ConnectionMode? weekRoute;
  final uniqueTerms = <(String code, String title, bool selected)>[];
  final seen = <String>{};
  for (final item in terms?.details ?? <FeatureDetail>[]) {
    if (item.presentation case final TermPresentation term) {
      if (term.code.isEmpty || !seen.add(term.code)) continue;
      uniqueTerms.add((term.code, item.title, term.selected));
    }
  }
  final termWeeksList = uniqueTerms.isEmpty
      ? const <CachedFeatureProjection?>[]
      : await Future.wait([
          for (final term in uniqueTerms)
            read(
              FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term.$1),
            ),
        ]);
  for (var i = 0; i < uniqueTerms.length; i++) {
    if (uniqueTerms[i].$1 == agendaTerm) {
      currentWeeks = _weekIndex(termWeeksList[i]);
      weekRoute = termWeeksList[i]?.route;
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
    owner: owner,
    read: read,
    selectedTerms: selectedTerms,
    semesters: semesters,
  );
  check();
  if (queryAgenda != null && currentWeeks == null && agendaTerm.isNotEmpty) {
    final value = await read(
      FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: agendaTerm),
    );
    currentWeeks = _weekIndex(value);
    weekRoute = value?.route;
  }
  AgendaQueryResult? agenda;
  try {
    check();
    agenda = await queryAgenda?.call(
      currentWeeks ?? [],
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
    weeks: currentWeeks ?? [],
    agenda: agenda,
  );
}

Future<void> _readWidgetWeekSchedules({
  required String owner,
  required Future<CachedFeatureProjection?> Function(FeatureQuery) read,
  required List<
    ({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks})
  >
  selectedTerms,
  required List<Map<String, Object?>> semesters,
}) async {
  final weekReads = <Future<CachedFeatureProjection?>>[];
  final slices = <({int start, int length})>[];
  for (final item in selectedTerms) {
    final start = weekReads.length;
    for (final week in item.weeks) {
      weekReads.add(
        read(
          FeatureQuery(
            view: FeatureQueryView.scheduleWeek,
            term: item.candidate.code,
            week: week.week.number,
          ),
        ),
      );
    }
    slices.add((start: start, length: item.weeks.length));
  }
  final schedules = weekReads.isEmpty
      ? const <CachedFeatureProjection?>[]
      : await Future.wait(weekReads);
  for (var t = 0; t < selectedTerms.length; t++) {
    final semester = _exportWidgetSemester(
      owner,
      selectedTerms[t],
      schedules,
      slices[t],
    );
    if (semester != null) semesters.add(semester);
  }
}

List<WeekPresentation> _weekIndex(CachedFeatureProjection? value) =>
    value?.details
        .map((detail) => detail.presentation)
        .whereType<WeekPresentation>()
        .toList() ??
    [];

Future<WeekPresentation?> readWidgetDateWeek({
  required OfflineQueryBackend backend,
  required String owner,
  required RoutePolicy policy,
  required DateTime date,
  required String term,
  required bool Function() isCurrent,
}) async {
  Future<CachedFeatureProjection?> read(FeatureQuery query) async {
    if (!isCurrent()) return null;
    final value = (await backend.readCachedQuery(
      FeatureId.schedule,
      query,
      policy,
    )).projection;
    return isCurrent() &&
            value != null &&
            value.complete &&
            value.accountId == owner &&
            value.feature == FeatureId.schedule &&
            value.readContext.hasSameQuery(query)
        ? value
        : null;
  }

  if (term.isNotEmpty) {
    final direct = _weekIndex(
      await read(
        FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
      ),
    ).where((week) => week.requestTerm == term).toList();
    final hit = homeWeekOn(direct, date);
    if (hit != null) return hit;
  }
  final terms = await read(
    const FeatureQuery(view: FeatureQueryView.scheduleTerms),
  );
  final codes = [
    for (final detail in terms?.details ?? <FeatureDetail>[])
      if (detail.presentation case TermPresentation(
        :final code,
      ) when code.isNotEmpty && code != term)
        code,
  ];
  final seen = <String>{};
  final uniqueCodes = [
    for (final c in codes)
      if (seen.add(c)) c,
  ];
  final results = uniqueCodes.isEmpty
      ? const <CachedFeatureProjection?>[]
      : await Future.wait([
          for (final code in uniqueCodes)
            read(
              FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: code),
            ),
        ]);
  final weeks = <WeekPresentation>[];
  for (var i = 0; i < uniqueCodes.length; i++) {
    final code = uniqueCodes[i];
    weeks.addAll(
      _weekIndex(results[i]).where((week) => week.requestTerm == code),
    );
  }
  return homeWeekOn(weeks, date);
}

typedef _ParsedWidgetWeek = ({
  String title,
  WeekPresentation week,
  DateTime start,
  DateTime end,
});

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
  required List<CachedFeatureProjection?> termWeeksList,
  required DateTime campusDay,
  required String agendaTerm,
}) {
  final windowEnd = campusDay.add(const Duration(days: 13));
  final candidates = <_TermWidgetCandidate>[];
  final overlapping = <_TermWidgetCandidate>[];
  for (var i = 0; i < uniqueTerms.length; i++) {
    final (code, title, selected) = uniqueTerms[i];
    final weeks = termWeeksList[i];
    if (weeks == null || weeks.details.isEmpty || weeks.details.length > 80) {
      continue;
    }
    final parsed = _parseWidgetWeeks(code, weeks.details);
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
      fetchedAt: weeks.fetchedAt,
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

List<_ParsedWidgetWeek>? _parseWidgetWeeks(
  String code,
  List<FeatureDetail> details,
) {
  final parsed = <_ParsedWidgetWeek>[];
  final numbers = <int>{};
  for (final detail in details) {
    if (detail.presentation is! WeekPresentation) return null;
    final week = detail.presentation! as WeekPresentation;
    final start = _date(week.startDate), end = _date(week.endDate);
    if (week.number < 1 ||
        !numbers.add(week.number) ||
        week.requestTerm != code ||
        week.responseTerm != code ||
        start == null ||
        end == null ||
        start.weekday != DateTime.monday ||
        end.difference(start).inDays != 6) {
      return null;
    }
    parsed.add((title: detail.title, week: week, start: start, end: end));
  }
  return parsed;
}

Map<String, Object?>? _exportWidgetSemester(
  String owner,
  ({_TermWidgetCandidate candidate, List<_ParsedWidgetWeek> weeks}) item,
  List<CachedFeatureProjection?> schedules,
  ({int start, int length}) slice,
) {
  final exported = <Map<String, Object?>>[];
  for (var w = 0; w < slice.length; w++) {
    final parsed = item.weeks[w];
    final schedule = schedules[slice.start + w];
    if (schedule == null || schedule.details.length > 512) return null;
    final courses = <Map<String, Object?>>[];
    final presentations = <ScheduleCoursePresentation>[];
    for (final course in schedule.details) {
      if (course.presentation case final ScheduleCoursePresentation data) {
        if (data.dayOfWeek == null ||
            data.dayOfWeek! < 1 ||
            data.dayOfWeek! > 7)
          continue;
        presentations.add(data);
        courses.add({
          'name': course.title,
          'day': data.dayOfWeek,
          'begin': data.beginSection,
          'end': data.endSection,
          'startTime': data.beginTime,
          'endTime': data.endTime,
          'place': data.place,
          'weeksAndTeachers': data.weeksAndTeachers,
        });
      }
    }
    final overview = schedule.overview;
    final times = scheduleSectionTimes(
      courses: presentations,
      explicit: overview is ScheduleWeekOverview ? overview.sectionTimes : [],
      code: overview is ScheduleWeekOverview ? overview.code : null,
    );
    exported.add({
      'number': parsed.week.number,
      'link': widgetLink(
        owner,
        'schedule',
        scheduleWeek: (term: item.candidate.code, number: parsed.week.number),
      ),
      'name': parsed.title,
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
