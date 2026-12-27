import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/classroom/content.dart';
import 'package:ubaa_app/src/ui/shared/app_bar_slot.dart';

BridgeClassroomQuery queryData(
  List<ClassroomInfo> rooms, {
  String floorName = '教学楼',
}) => BridgeClassroomQuery(
  code: 0,
  message: '',
  floors: [BridgeClassroomFloor(name: floorName, rooms: rooms)],
);

ClassroomInfo room(
  String title, {
  String id = 'F',
  String sections = '1,3,13',
}) => ClassroomInfo(
  id: 'ID-$title',
  floorId: id,
  name: title,
  availableSections: sections,
);

void main() {
  testWidgets('此刻空闲按当前节次筛选且仅查询当天时出现', (tester) async {
    await withClock(Clock.fixed(DateTime.utc(2026, 9, 9, 0, 20)), () async {
      Future<void> mount(DateTime date) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClassroomContent(
              campus: 2,
              date: date,
              data: queryData([
                room('此刻可用', sections: '1,3'),
                room('稍后可用', sections: '2,13'),
              ]),
            ),
          ),
        ),
      );
      await mount(DateTime(2026, 9, 9));
      await tester.pumpAndSettle();
      expect(find.text('当前第 1 节'), findsOneWidget);
      expect(find.text('此刻可用'), findsOneWidget);
      expect(find.text('稍后可用'), findsOneWidget);
      final chip = find.widgetWithText(FilterChip, '此刻空闲');
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(tester.widget<FilterChip>(chip).selected, isTrue);
      expect(find.text('此刻可用'), findsOneWidget);
      expect(find.text('稍后可用'), findsNothing);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(find.text('稍后可用'), findsOneWidget);
      await tester.tap(chip);
      await tester.pumpAndSettle();
      await mount(DateTime(2026, 9, 10));
      await tester.pumpAndSettle();
      expect(chip, findsNothing);
      expect(find.text('此刻可用'), findsOneWidget);
      expect(find.text('稍后可用'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  for (final changeDate in [false, true]) {
    testWidgets('正文切换${changeDate ? '日期' : '校区'}回调新参数并保留类型安全', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final queries = <({int campus, DateTime date})>[];
      final slot = ValueNotifier<Map<FeatureId, Widget>>(const {});
      addTearDown(slot.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: UiAppBarSlot(
            slot: slot,
            isAlive: () => true,
            child: Scaffold(
              appBar: AppBar(
                actions: [
                  ValueListenableBuilder<Map<FeatureId, Widget>>(
                    valueListenable: slot,
                    builder: (_, slots, _) =>
                        slots[FeatureId.classroom] ?? const SizedBox.shrink(),
                  ),
                ],
              ),
              body: ClassroomContent(
                campus: 2,
                date: DateTime(2026, 9, 9),
                data: queryData([room('合成教室')]),
                onChangeQuery:
                    ({required int campus, required DateTime date}) async {
                      queries.add((campus: campus, date: date));
                    },
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      if (changeDate) {
        await tester.tap(find.byIcon(Icons.date_range));
        await tester.pumpAndSettle();
        await tester.tap(find.text('10').last);
        await tester.tap(find.text('确定'));
      } else {
        await tester.tap(find.byTooltip('切换校区'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(CheckedPopupMenuItem<int>, '杭州'));
      }
      await tester.pumpAndSettle();
      expect(queries.single.campus, changeDate ? 2 : 3);
      expect(queries.single.date, DateTime(2026, 9, changeDate ? 10 : 9));
    });
  }

  testWidgets('同楼名不同floorId不拆组，无服务端分页时全部教室可连续滚动', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(834, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClassroomContent(
            campus: 2,
            date: DateTime(2026, 9, 9),
            data: queryData([
              for (var i = 0; i < 42; i++) room('合成教室$i', id: 'F$i'),
            ]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('教学楼'), findsAtLeastNWidgets(1));
    expect(find.byTooltip('下一页'), findsNothing);
    final scroll = find.byType(Scrollable).hitTestable().last;
    await tester.scrollUntilVisible(
      find.text('合成教室41'),
      300,
      scrollable: scroll,
    );
    expect(find.text('合成教室41'), findsOneWidget);
    expect(find.text('14').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
