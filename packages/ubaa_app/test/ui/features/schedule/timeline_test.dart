import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/schedule/content.dart';
import 'package:ubaa_app/src/ui/features/schedule/page.dart';

void main() {
  testWidgets('空周在在线、缓存与刷新状态之间保留网格和滚动位置', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    const key = ScheduleWeekKey(term: '20261', week: 5);
    final slot = store.dynamicSlot<ReadResult<WeeklySchedule>>(key);
    final emptyWeek = ReadResult<WeeklySchedule>(
      data: const WeeklySchedule(
        arrangedList: [],
        code: '5',
        name: '第5周',
        sectionTimes: [],
      ),
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.persisted,
        fetchedAt: DateTime.utc(2026, 11, 12),
        complete: true,
        savedForOffline: true,
      ),
    );
    slot.seed(emptyWeek, updatedAt: DateTime.utc(2026, 11, 12), stale: true);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SchedulePage(
            store: store,
            cacheEpoch: 0,
            initialTerm: '20261',
            initialWeek: 5,
            loadTerms: (_) async => const ReadResult<List<Term>>(data: []),
            loadWeeks: (_, _) async => const ReadResult<List<Week>>(data: []),
          ),
        ),
      ),
    );
    await tester.pump();
    final grid = find.byType(ScheduleContent);
    expect(grid, findsOneWidget);
    final gridState = tester.state(grid);
    await tester.drag(
      find.byKey(const ValueKey('schedule-grid-scroll')),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();

    // 在刷新中、在线、再次过期状态之间切换，保留网格状态与滚动位置。
    slot.seed(emptyWeek, updatedAt: DateTime.utc(2026, 11, 12), stale: false);
    await tester.pump();
    expect(tester.state(grid), same(gridState));
    slot.seed(emptyWeek, updatedAt: DateTime.utc(2026, 11, 13), stale: true);
    await tester.pump();
    expect(tester.state(grid), same(gridState));
    final scroll = tester.state<ScrollableState>(
      find.descendant(
        of: find.byKey(const ValueKey('schedule-grid-scroll')),
        matching: find.byType(Scrollable),
      ),
    );
    expect(scroll.position.pixels, greaterThan(0));
  });

  for (final width in [320.0, 1280.0]) {
    testWidgets('稀疏课程在$width宽度补齐校历作息', (tester) async {
      await _mount(
        tester,
        width,
        courses: const [
          CourseClass(
            courseCode: 'demo',
            courseName: '合成课程',
            dayOfWeek: 1,
            beginSection: 1,
            endSection: 2,
            beginTime: '08:00',
            endTime: '09:35',
          ),
        ],
      );
      expect(find.text('08:00\n08:45'), findsOneWidget);
      expect(find.text('08:50\n09:35'), findsOneWidget);
      await tester.drag(
        find.byKey(const ValueKey('schedule-grid-scroll')),
        const Offset(0, -750),
      );
      await tester.pumpAndSettle();
      expect(find.text('21:30\n22:15').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
    testWidgets('空周完整时间轴在$width宽度保持可见', (tester) async {
      await _mount(
        tester,
        width,
        sectionTimes: scheduleSectionTimes(
          courses: const [],
          explicit: const [
            SectionTime(section: 1, start: '08:00', end: '08:45'),
            SectionTime(section: 2, start: '08:50', end: '09:35'),
            SectionTime(section: 3, start: '09:50', end: '10:35'),
          ],
        ),
      );
      expect(find.text('本周暂无课程'), findsOneWidget);
      expect(find.text('08:00\n08:45'), findsOneWidget);
      expect(find.text('09:50\n10:35'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}

Future<void> _mount(
  WidgetTester tester,
  double width, {
  List<CourseClass> courses = const [],
  List<SectionTime> sectionTimes = const [],
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 900);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ScheduleContent(courses: courses, sectionTimes: sectionTimes),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
