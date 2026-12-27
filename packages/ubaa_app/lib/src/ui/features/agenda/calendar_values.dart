import 'dart:math' as math;
import 'package:ubaa_app/domain.dart';
import 'format.dart';

export 'package:ubaa_app/domain.dart' show agendaDay, agendaStart, agendaEnd;

DateTime? agendaCachedStart(AgendaEntry entry) => entry.timing.from != null
    ? agendaParseDay('${entry.timing.from}T00:00:00Z')
    : agendaCachedValue(entry.timing.start);

DateTime? agendaCachedEnd(AgendaEntry entry) => entry.timing.to != null
    ? agendaParseDay('${entry.timing.to}T00:00:00Z')
    : agendaCachedValue(entry.timing.end);

DateTime agendaWeekStart(DateTime value) =>
    agendaDay(value).subtract(Duration(days: value.weekday - 1));
DateTime agendaShiftMonth(DateTime value, int offset) {
  final first = DateTime.utc(value.year, value.month + offset);
  final last = DateTime.utc(first.year, first.month + 1, 0).day;
  return DateTime.utc(first.year, first.month, math.min(value.day, last));
}

String agendaEntryKey(AgendaEntry entry) => switch (entry.local) {
  final local? => 'local:${local.itemId}:${local.recurrenceId}',
  null => 'school:${entry.school!.key.source}:${entry.school!.key.upstreamId}',
};

DateTime? agendaEntryDate(AgendaEntry entry, {bool adjustMidnight = false}) =>
    agendaCachedStart(entry) ??
    agendaDisplayDue(entry, adjustMidnight: adjustMidnight) ??
    agendaCachedEnd(entry);

bool agendaOverlaps(
  DateTime start,
  DateTime end,
  DateTime otherStart,
  DateTime otherEnd,
) => start.isBefore(otherEnd) && end.isAfter(otherStart);

bool agendaOnDay(
  AgendaEntry entry,
  DateTime day, {
  bool adjustMidnight = false,
}) {
  final start = agendaCachedStart(entry), end = agendaCachedEnd(entry);
  final date = agendaDay(day);
  if (start != null && end != null && end.isAfter(start)) {
    return agendaOverlaps(start, end, date, date.add(const Duration(days: 1)));
  }
  final point = agendaEntryDate(entry, adjustMidnight: adjustMidnight);
  return point != null && agendaDay(point) == date;
}

/// 在可见日期范围内一次分组，跨日事项同时进入覆盖到的日期，结束时刻不包含在内。
Map<DateTime, List<AgendaEntry>> agendaEntriesByDay(
  Iterable<AgendaEntry> entries,
  DateTime first,
  int days, {
  bool adjustMidnight = false,
}) {
  final from = agendaDay(first);
  final until = from.add(Duration(days: days));
  final groups = <DateTime, List<AgendaEntry>>{};
  for (final entry in entries) {
    final start = agendaCachedStart(entry), end = agendaCachedEnd(entry);
    if (start != null && end != null && end.isAfter(start)) {
      var day = agendaDay(start);
      if (day.isBefore(from)) day = from;
      while (day.isBefore(until) && day.isBefore(end)) {
        (groups[day] ??= []).add(entry);
        day = day.add(const Duration(days: 1));
      }
    } else {
      final point =
          start ??
          agendaDisplayDue(entry, adjustMidnight: adjustMidnight) ??
          end;
      if (point == null) continue;
      final day = agendaDay(point);
      if (!day.isBefore(from) && day.isBefore(until))
        (groups[day] ??= []).add(entry);
    }
  }
  return groups;
}

/// 预建课程时间索引，按天分桶，避免列表/周/月视图逐条扫描全部日程造成 O(M×N)。
final class AgendaCourseConflictIndex {
  AgendaCourseConflictIndex(Iterable<AgendaEntry> entries) : _source = entries;

  final Iterable<AgendaEntry> _source;
  Map<DateTime, List<({AgendaEntry entry, DateTime start, DateTime end})>>?
  _byDay;

  Map<DateTime, List<({AgendaEntry entry, DateTime start, DateTime end})>>
  _index() {
    if (_byDay case final cached?) return cached;
    final buckets =
        <DateTime, List<({AgendaEntry entry, DateTime start, DateTime end})>>{};
    for (final course in _source) {
      if (course.school?.navigation.feature != AgendaFeature.schedule ||
          course.timing.kind != AgendaTimingKind.period) {
        continue;
      }
      final start = agendaCachedStart(course);
      final end = agendaCachedEnd(course);
      if (start == null || end == null || !end.isAfter(start)) continue;
      final record = (entry: course, start: start, end: end);
      var day = agendaDay(start);
      final lastDay = agendaDay(end.subtract(const Duration(microseconds: 1)));
      while (!day.isAfter(lastDay)) {
        (buckets[day] ??= []).add(record);
        day = day.add(const Duration(days: 1));
      }
    }
    return _byDay = buckets;
  }

  List<AgendaEntry> forContent(AgendaContent content) {
    final start = agendaCachedValue(content.start),
        end = agendaCachedValue(content.end);
    if (content.kind != AgendaKind.event || start == null || end == null) {
      return const [];
    }
    return _overlapping(start, end);
  }

  List<AgendaEntry> forEntry(AgendaEntry entry) {
    if (entry.local case final local?) return forContent(local.content);
    if (entry.school?.navigation.feature != AgendaFeature.cgyy ||
        entry.timing.kind != AgendaTimingKind.period) {
      return const [];
    }
    final start = agendaCachedStart(entry), end = agendaCachedEnd(entry);
    if (start == null || end == null || !end.isAfter(start)) return const [];
    return _overlapping(start, end);
  }

  List<AgendaEntry> _overlapping(DateTime start, DateTime end) {
    final buckets = _index();
    if (buckets.isEmpty) return const [];
    final startDay = agendaDay(start);
    final endDay = agendaDay(
      end.isAfter(start) ? end.subtract(const Duration(microseconds: 1)) : end,
    );
    if (startDay == endDay) {
      final list = buckets[startDay];
      if (list == null) return const [];
      return [
        for (final c in list)
          if (agendaOverlaps(start, end, c.start, c.end)) c.entry,
      ];
    }
    final firstDay = startDay.isBefore(endDay) ? startDay : endDay;
    final lastDay = startDay.isAfter(endDay) ? startDay : endDay;
    final seen = <AgendaEntry>{};
    final matches = <AgendaEntry>[];
    var day = firstDay;
    while (!day.isAfter(lastDay)) {
      for (final c in buckets[day] ?? const []) {
        if (agendaOverlaps(start, end, c.start, c.end) && seen.add(c.entry)) {
          matches.add(c.entry);
        }
      }
      day = day.add(const Duration(days: 1));
    }
    return matches;
  }
}

List<AgendaEntry> agendaContentConflicts(
  AgendaContent content,
  Iterable<AgendaEntry> entries,
) => AgendaCourseConflictIndex(entries).forContent(content);

List<AgendaEntry> agendaEntryConflicts(
  AgendaEntry entry,
  Iterable<AgendaEntry> entries,
) => AgendaCourseConflictIndex(entries).forEntry(entry);

/// 与课程同名且时段重叠的签到条目归入该课程，返回（条目，签到）。
List<(AgendaEntry, AgendaEntry?)> agendaAttachSignins(
  List<AgendaEntry> entries,
) {
  final attached = <AgendaEntry>{};
  final out = <(AgendaEntry, AgendaEntry?)>[];
  for (final entry in entries) {
    AgendaEntry? signin;
    final start = agendaCachedStart(entry), end = agendaCachedEnd(entry);
    if (entry.school?.navigation.feature == AgendaFeature.schedule &&
        start != null &&
        end != null) {
      for (final other in entries) {
        if (attached.contains(other) ||
            !agendaSigninMatches(other, entry, start, end))
          continue;
        signin = other;
        attached.add(other);
        break;
      }
    }
    out.add((entry, signin));
  }
  return [
    for (final item in out)
      if (!attached.contains(item.$1)) item,
  ];
}

bool agendaSigninMatches(
  AgendaEntry signin,
  AgendaEntry course,
  DateTime start,
  DateTime end,
) {
  if (signin.school?.navigation.feature != AgendaFeature.signin ||
      signin.school!.title != course.school?.title) {
    return false;
  }
  final s = agendaCachedStart(signin), e = agendaCachedEnd(signin) ?? s;
  return s != null &&
      e != null &&
      s.isBefore(end) &&
      !e.isBefore(start) &&
      agendaDay(s) == agendaDay(start);
}
