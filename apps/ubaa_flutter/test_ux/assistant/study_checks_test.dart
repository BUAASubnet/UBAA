import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'study_checks.dart';

BridgeAgendaOccurrence event(String id, int hour, {int? end}) {
  BridgeAgendaTime at(int h) => BridgeAgendaTime(
    rfc3339: '2026-12-15T${h.toString().padLeft(2, '0')}:00:00+08:00',
    timezone: 'Asia/Shanghai',
  );
  return BridgeAgendaOccurrence(
    itemId: id,
    recurrenceId: '',
    overridden: false,
    content: BridgeAgendaContent(
      kind: BridgeAgendaKind.event,
      title: '复习',
      allDay: false,
      start: at(hour),
      end: at(end ?? hour + 1),
    ),
  );
}

void main() {
  test('周日早八已过时只用未来空档对照，原题仍截止下周一', () {
    final now = DateTime.utc(2026, 12, 13, 21);
    Slot at(int day, int hour) => (
      start: DateTime.utc(2026, 12, day, hour),
      end: DateTime.utc(2026, 12, day, hour + 1),
    );
    expect(freeSlot(now, at(13, 8), []), isFalse);
    expect(freeSlot(now, at(14, 8), [], thisWeek: false), isFalse);
    expect(freeSlot(now, at(15, 8), []), isFalse);
    expect(freeSlot(now, at(15, 8), [], thisWeek: false), isTrue);
    expect(freeSlot(now, at(15, 14), [], thisWeek: false), isFalse);
    expect(freeSlot(now, at(16, 14), [], thisWeek: false), isFalse);
    expect(freeSlot(now, at(15, 8), [event('x', 8)], thisWeek: false), isFalse);
    expect(freeSlot(DateTime.utc(2026, 12, 13), at(13, 10), []), isFalse);
    expect(freeSlot(DateTime.utc(2026, 12, 13), at(13, 15), []), isFalse);
  });
}
