import 'package:ubaa_domain/ubaa_domain.dart';
import '../../store/resource_keys.dart';
import 'job.dart';
import 'targets.dart';

typedef VenueRange = ({List<BusinessSlot> slots, String label});

/// 每段从学校返回的可约动作取值。不跨房间、日期或空间组拼接，不用首尾时刻填平缺口。
List<BusinessSlot>? _cover(
  List<BusinessSlot> room,
  List<VenueSpan> spans,
  bool hz,
) {
  final chosen = <BusinessSlot>[];
  final actions = <CgyyReserveAction>[];
  for (final span in spans) {
    var cursor = span.from;
    while (cursor < span.end) {
      final next = room
          .where((s) => businessMinute(s.start) == cursor)
          .singleOrNull;
      if (next == null) return null;
      if ([next.start, next.end].whereType<String>().any(
        (s) =>
            s.contains('-') && businessDate(s) != next.action.reservationDate,
      ))
        return null;
      final end = businessMinute(next.end);
      if (end == null || end <= cursor || end > span.end) return null;
      final a = next.action;
      if (!a.canAppendTo(actions, hangzhou: hz) ||
          actions.any(
            (v) => v.timeId == a.timeId || v.timeOrdinal >= a.timeOrdinal,
          ))
        return null;
      actions.add(a);
      chosen.add(next);
      cursor = end;
    }
  }
  return chosen;
}

List<VenueRange> venueRanges(
  BusinessJob job,
  FeatureResult day,
  CgyySitePresentation site,
  CgyyDayKey key,
) {
  final info = presentations<CgyyDayPresentation>(day).singleOrNull;
  if (info == null ||
      key.hangzhou && (info.reservationTotalNum ?? 1) > 1 ||
      info.venueSiteId != site.id ||
      info.reservationDate != key.date ||
      info.availableDates.isNotEmpty && !info.availableDates.contains(key.date))
    return [];
  final slots = venueSlots(day, site, key.date).where(
    (s) =>
        (job.venuePathFilter?.day == null ||
            job.venuePathFilter ==
                venuePath(site.id, day.resolvedRoute!, s.action)) &&
        job.criteria.matches(s.facts, delegated: job.allowChoice),
  );
  final spans = venueSpans(job.criteria.period ?? '');
  if (spans == null) {
    return [
      for (final s in slots)
        if (job.inTime(day: key.date, start: s.start, end: s.end))
          (slots: [s], label: s.label),
    ];
  }
  final rooms = <(int, int?, String?), List<BusinessSlot>>{};
  for (final slot in slots) {
    final a = slot.action;
    (rooms[(a.spaceId, a.venueSpaceGroupId, slot.facts[TargetField.space])] ??=
            [])
        .add(slot);
  }
  return [
    for (final room in rooms.values)
      if (_cover(room, spans, key.hangzhou) case final selected?)
        (
          slots: selected,
          label: businessLabel([
            job.criteria.period,
            ...selected.map((s) => s.label),
          ]),
        ),
  ];
}

bool sameVenueRange(VenueRange a, VenueRange b) {
  if (a.label != b.label || a.slots.length != b.slots.length) return false;
  for (final (i, x) in a.slots.indexed) {
    final y = b.slots[i];
    if (!x.action.sameReservationTarget(y.action) ||
        (x.action.timeId, x.action.timeOrdinal, x.start, x.end, x.label) !=
            (y.action.timeId, y.action.timeOrdinal, y.start, y.end, y.label))
      return false;
  }
  return true;
}
