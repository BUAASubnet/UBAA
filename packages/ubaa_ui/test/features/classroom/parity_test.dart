import 'package:clock/clock.dart';
import 'package:ubaa_ui/src/features/classroom/content.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../assignments/content_test.dart' show showFeature;

FeatureDetail room(
  String title, {
  String floor = '教学楼',
  String id = 'F',
  String sections = '1,3,13',
}) => FeatureDetail(
  title: title,
  fields: const [FeatureField(label: '原字段', value: '保留值')],
  space: ClassroomRecord(
    roomId: 'ID-$title',
    floorId: id,
    floorName: floor,
    availableSections: sections,
    queryDate: '2026-09-09',
    campus: 2,
  ),
);
void main() {
  testWidgets('此刻空闲按当前节次筛选且仅查询当天时出现', (tester) async {
    await withClock(Clock.fixed(DateTime.utc(2026, 9, 9, 0, 20)), () async {
      Future<void> mount(DateTime date) => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ClassroomContent(
              query: FeatureQuery(date: date),
              details: [
                room('此刻可用', sections: '1,3'),
                room('稍后可用', sections: '2,13'),
              ],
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
    testWidgets('正文切换${changeDate ? '日期' : '校区'}清除已应用的旧楼层节次', (tester) async {
      final queries = <FeatureQuery>[];
      await showFeature(
        tester,
        FeatureId.classroom,
        [room('合成教室')],
        queries,
        size: const Size(390, 900),
        query: FeatureQuery(
          date: DateTime(2026, 9, 9),
          campus: 2,
          floorId: 'F',
          section: '3',
        ),
      );
      if (changeDate) {
        // 日期芯片显示中文日期，按日期图标定位。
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
      expect(queries.single.floorId, isNull);
      expect(queries.single.section, isNull);
    });
  }
  testWidgets('同楼名不同floorId不拆组，无服务端分页时全部教室可连续滚动', (tester) async {
    await showFeature(
      tester,
      FeatureId.classroom,
      [for (var i = 0; i < 42; i++) room('合成教室$i', id: 'F$i')],
      [],
      size: const Size(834, 1000),
    );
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
