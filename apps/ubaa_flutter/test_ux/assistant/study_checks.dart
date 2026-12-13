import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

typedef Slot = ({DateTime start, DateTime end});
typedef Events = List<BridgeAgendaOccurrence>;

List<({String title, Slot slot})> studyRows(DateTime now, String plan) {
  final pattern = RegExp(
    r'^第 \d+ 项 · ([^\n]+)\n(\d\d-\d\d \d\d:\d\d) – (\d\d-\d\d \d\d:\d\d)(?: · [^\n]+)?$',
    multiLine: true,
  );
  DateTime time(String value) {
    final year = value.startsWith('01-') && now.month == 12
        ? now.year + 1
        : now.year;
    return DateTime.parse('$year-${value.replaceAll(' ', 'T')}Z');
  }

  return [
    for (final m in pattern.allMatches(plan))
      (title: m[1]!, slot: (start: time(m[2]!), end: time(m[3]!))),
  ];
}

Slot? localSlot(BridgeAgendaOccurrence e) {
  final a = e.content.start, b = e.content.end;
  if (a == null || b == null) return null;
  return (
    start: campusDate(DateTime.parse(a.rfc3339)),
    end: campusDate(DateTime.parse(b.rfc3339)),
  );
}

/// 独立核对北京墙钟时间，不用被测规划器计算预期结果。
bool freeSlot(
  DateTime now,
  Slot slot,
  Events existing, {
  bool thisWeek = true,
}) {
  final today = agendaDay(now);
  final day = agendaDay(slot.start);
  final monday = today.add(Duration(days: 8 - now.weekday));
  final offset = day.difference(today).inDays;
  final weekly = offset % 7;
  bool overlaps(DateTime a, DateTime b) =>
      slot.start.isBefore(b) && slot.end.isAfter(a);
  bool occupied(int from, int to) => overlaps(
    day.add(Duration(minutes: from)),
    day.add(Duration(minutes: to)),
  );
  return slot.start.isBefore(slot.end) &&
      !slot.start.isBefore(now) &&
      !slot.end.isAfter(day.add(const Duration(days: 1))) &&
      (!thisWeek || !slot.end.isAfter(monday)) &&
      // 课程按教学周重复，考试只在本周；明天下午还有研讨室预约。
      !(weekly == 0 && occupied(590, 685)) &&
      !(weekly == 1 && (occupied(480, 575) || occupied(590, 685))) &&
      !(({0, 2, 3, 4}.contains(weekly) || offset == 1) && occupied(840, 935)) &&
      !(offset == 0 && occupied(1260, 1320)) &&
      !(offset == 1 && day.isBefore(monday) && occupied(1080, 1140)) &&
      !(offset >= 2 && day.isBefore(monday) && occupied(600, 660)) &&
      !existing
          .map(localSlot)
          .whereType<Slot>()
          .any((e) => overlaps(e.start, e.end));
}

bool retained(Events before, Events after) =>
    before.every((b) => after.contains(b));

bool shiftedBatch(Events before, Events created, Events shifted) {
  final byId = {for (final e in shifted) e.itemId: e};
  if (created.isEmpty ||
      shifted.length != before.length + created.length ||
      !retained(before, shifted) ||
      created.map((e) => e.itemId).toSet().length != created.length) {
    return false;
  }
  const hour = Duration(hours: 1);
  for (final item in created) {
    final actual = byId[item.itemId];
    final prior = localSlot(item);
    if (actual == null ||
        prior == null ||
        actual.content.title != item.content.title ||
        actual.content.courseName != item.content.courseName ||
        actual.content.location != item.content.location ||
        localSlot(actual) !=
            (start: prior.start.add(hour), end: prior.end.add(hour))) {
      return false;
    }
  }
  return true;
}
