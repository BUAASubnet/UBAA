import 'dart:collection';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/agenda/calendar/entry_chip.dart';
import 'package:ubaa_ui/src/features/agenda/calendar/month_grid.dart';
import 'package:ubaa_ui/src/features/agenda/format.dart';
import 'package:ubaa_ui/src/features/agenda/list_content.dart';
import 'package:ubaa_ui/src/features/agenda/week_content.dart';

class _CountedList<T> extends ListBase<T> {
  _CountedList(this.source);
  final List<T> source;
  int reads = 0;

  @override
  int get length => source.length;

  @override
  set length(int value) => throw UnsupportedError('只读');

  @override
  T operator [](int index) {
    reads++;
    return source[index];
  }

  @override
  void operator []=(int index, T value) => throw UnsupportedError('只读');
}

AgendaTime _at(int day, int hour) => AgendaTime(
  rfc3339:
      '2026-11-${day.toString().padLeft(2, '0')}T${hour.toString().padLeft(2, '0')}:00:00+08:00',
  timezone: 'Asia/Shanghai',
);

AgendaEntry _schoolEntry(
  int id, {
  required AgendaFeature feature,
  required int day,
  required int startHour,
  required int endHour,
  String title = '合成日程事项',
}) {
  final timing = AgendaTiming(
    kind: AgendaTimingKind.period,
    start: _at(day, startHour),
    end: _at(day, endHour),
  );
  return AgendaEntry(
    school: SchoolAgendaItem(
      key: SchoolAgendaKey(source: feature.name, upstreamId: '$id'),
      timing: timing,
      title: title,
      subtitle: '',
      statusLabel: '正常',
      upstreamStatus: AgendaUpstreamStatus(feature: feature, completed: false),
      navigation: AgendaNavigation(feature: feature),
      homeTodo: false,
    ),
    timing: timing,
    soon: false,
    completed: false,
    hidden: false,
  );
}

void main() {
  test('agendaCachedValue 缓存相同 rfc3339 的 DateTime 解析结果', () {
    final time = AgendaTime(
      rfc3339: '2026-11-05T08:30:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    final a = agendaCachedValue(time);
    final b = agendaCachedValue(time);
    expect(a, isNotNull);
    expect(identical(a, b), isTrue);
  });

  testWidgets(
    'AgendaEntryTile 与 AgendaEntryChip 不使用 Opacity(saveLayer) 与 IntrinsicHeight',
    (tester) async {
      final endedEntry = _schoolEntry(
        1,
        feature: AgendaFeature.cgyy,
        day: 5,
        startHour: 8,
        endHour: 9,
        title: '已结束研讨室',
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                AgendaEntryTile(
                  entry: endedEntry,
                  now: DateTime.utc(2026, 11, 5, 12),
                  onOpen: () {},
                  onComplete: (_) {},
                ),
                AgendaEntryChip(entry: endedEntry, label: '全天标签', onTap: () {}),
              ],
            ),
          ),
        ),
      );
      expect(
        find.descendant(
          of: find.byType(AgendaEntryTile),
          matching: find.byType(Opacity),
        ),
        findsNothing,
      );
      expect(find.byType(IntrinsicHeight), findsNothing);
    },
  );

  testWidgets('AgendaWeekContent 与 AgendaMonthGrid 预计算课程冲突不产生 O(M*N) 扫描', (
    tester,
  ) async {
    final entries = [
      for (var i = 0; i < 40; i++)
        _schoolEntry(
          i,
          feature: AgendaFeature.cgyy,
          day: 5,
          startHour: 8 + (i % 10),
          endHour: 9 + (i % 10),
          title: '编译技术实践$i',
        ),
    ];
    final courses = [
      for (var i = 0; i < 60; i++)
        _schoolEntry(
          1000 + i,
          feature: AgendaFeature.schedule,
          day: 2 + (i % 5),
          startHour: 8,
          endHour: 10,
          title: '高等数学$i',
        ),
    ];
    final all = _CountedList<AgendaEntry>([...entries, ...courses]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaWeekContent(
            date: DateTime.utc(2026, 11, 5),
            entries: entries,
            allEntries: all,
            onOpen: (_) {},
            onDate: (_) {},
          ),
        ),
      ),
    );
    expect(
      all.reads,
      lessThanOrEqualTo(all.length * 2),
      reason: '周视图应预建课程索引，避免每条日程重扫 allEntries',
    );

    all.reads = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaMonthGrid(
            date: DateTime.utc(2026, 11, 5),
            today: DateTime.utc(2026, 11, 5),
            entries: entries,
            allEntries: all,
            onSelected: (_) {},
            onOpen: (_) {},
          ),
        ),
      ),
    );
    expect(
      all.reads,
      lessThanOrEqualTo(all.length * 2),
      reason: '月视图网格应预建课程索引，避免每个 chip 重扫 allEntries',
    );
  });
}
