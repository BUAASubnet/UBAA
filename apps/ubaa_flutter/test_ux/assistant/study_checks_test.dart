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
  test('逐项校验原 ID、开始与结束时间，禁止漏移、换 ID 或改动旧事项', () {
    final old = event('old', 9);
    final created = [event('a', 11), event('b', 14)];
    bool check(List<BridgeAgendaOccurrence> rows) =>
        shiftedBatch([old], created, rows);
    expect(check([event('b', 15), old, event('a', 12)]), isTrue);
    expect(check([old, event('a', 12)]), isFalse);
    expect(check([old, event('a', 12), event('b', 14)]), isFalse);
    expect(check([old, event('a', 12), event('b', 15, end: 17)]), isFalse);
    expect(check([old, event('a', 12), event('c', 15)]), isFalse);
    expect(check([event('old', 10), event('a', 12), event('b', 15)]), isFalse);
    expect(shiftedBatch([old], [], [old]), isFalse);
  });
  test('委托卡片带科目和截止信息，建议卡片不带副标题；任意时间描述不能冒充方案', () {
    final rows = studyRows(
      DateTime.utc(2026, 12, 30),
      '复习计划\n第 1 项 · 复习 · 离散结构\n01-01 09:00 – 01-01 10:00 · 离散结构\n'
      '第 2 项 · 复习 · 算法设计\n01-02 09:00 – 01-02 10:00 · 算法设计 · 截止 01-02 11:00\n'
      '第 3 项 · 复习 · 图论\n01-03 08:00 – 01-03 09:00\n'
      '课表\n01-04 09:00 – 01-04 10:00',
    );
    expect(rows.map((r) => r.title), ['复习 · 离散结构', '复习 · 算法设计', '复习 · 图论']);
    expect(rows.first.slot.start, DateTime.utc(2027, 1, 1, 9));
    expect(rows.last.slot.end, DateTime.utc(2027, 1, 3, 9));
  });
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
