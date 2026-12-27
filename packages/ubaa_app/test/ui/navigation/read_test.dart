import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

void main() {
  testWidgets('清理业务缓存关闭旧周次面板，返回不复活已清内容', (tester) async {
    final state = await _show(tester);
    await state.openWeeks(tester);
    expect(find.text('第 8 周'), findsOneWidget);
    state.store.clearBusinessSlots();
    state.businessEpoch.value++;
    await tester.pumpAndSettle();
    expect(find.text('第 8 周'), findsNothing);
    expect(find.text('秋季学期'), findsNothing);
    expect(find.text('原课表'), findsNothing);
    expect(state.weeks, ['20261']);
    expect(state.client.fetchedDynamicSlots, isEmpty);
    expect(find.text('课表缓存已清空'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    expect(
      state.client.fetchedDynamicSlots.last,
      const ScheduleWeekKey(term: '20261', week: 7),
    );
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('原课表'), findsNothing);
  });

  testWidgets('关闭周次面板后无关缓存通知不会复活已退出的面板', (tester) async {
    final state = await _show(tester);
    await state.openWeeks(tester);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    state.readEpoch.value++;
    await tester.pumpAndSettle();
    expect(find.text('秋季学期'), findsOneWidget);
    expect(find.text('第 8 周'), findsNothing);
    expect(state.weeks, ['20261']);
  });

  testWidgets('缓存通知后权威周课表更新，旧查询不覆盖新结果', (tester) async {
    final state = await _show(tester);
    await state.openWeeks(tester);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    state.readEpoch.value++;
    await tester.pumpAndSettle();
    state.store.scheduleWeek.seed(
      fixtureWeek('权威更新后的结果'),
      updatedAt: DateTime.now(),
    );
    await tester.pumpAndSettle();
    expect(find.text('权威更新后的结果'), findsOneWidget);
    expect(find.text('原课表'), findsNothing);
    expect(find.text('第 8 周'), findsNothing);
    expect(find.byTooltip('关闭'), findsNothing);
  });

  testWidgets('点选周次入口仅按真实学期编码查一次，返回恢复原课表', (tester) async {
    final state = await _show(tester);
    await state.openWeeks(tester);
    expect(state.weeks, ['20261']);
    expect(find.text('第 8 周'), findsOneWidget);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(state.weeks, ['20261']);
    expect(state.client.fetchedDynamicSlots, isEmpty);
    expect(find.text('秋季学期'), findsOneWidget);
    expect(find.text('原课表'), findsOneWidget);
  });

  testWidgets('周次查询未完成就返回，迟到结果不覆盖原课表', (tester) async {
    final state = await _show(tester);
    state.pending = Completer<void>();
    await tester.tap(find.text('第 7 周'));
    await tester.pump();
    await tester.binding.handlePopRoute();
    await tester.pump();
    state.pending!.complete();
    await tester.pumpAndSettle();
    expect(find.text('秋季学期'), findsOneWidget);
    expect(find.text('原课表'), findsOneWidget);
    expect(find.text('第 8 周'), findsNothing);
    expect(state.weeks, ['20261']);
  });

  testWidgets('同账号恢复保留周次面板返回路径，仅重新核对已过期的父查询', (tester) async {
    final state = await _show(tester);
    await state.openWeeks(tester);
    state.readEpoch.value++;
    state.store.scheduleWeek.markStale();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    await state.store.revalidateStaleVisible();
    await tester.pumpAndSettle();
    expect(state.weeks, ['20261']);
    expect(state.client.fetchedCoreSlots, [CoreSlotId.scheduleWeek]);
    expect(find.text('恢复后的课程'), findsOneWidget);
    expect(find.text('第 8 周'), findsNothing);
  });
}

Future<_ScheduleFixture> _show(WidgetTester tester) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(800, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final state = _ScheduleFixture();
  addTearDown(state.businessEpoch.dispose);
  addTearDown(state.readEpoch.dispose);
  seedSchedule(state.store, fixtureWeek('原课表'));
  state.client.remoteCoreData[CoreSlotId.scheduleWeek] = fixtureWeek('恢复后的课程');
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: ListenableBuilder(
        listenable: Listenable.merge([state.businessEpoch, state.readEpoch]),
        builder: (_, _) => ShellFixture(
          store: state.store,
          initialDestination: UiDestination.study,
          readCacheEpoch: state.readEpoch.value,
          businessCacheEpoch: state.businessEpoch.value,
          onLoadScheduleWeeks: (term, _) async {
            state.weeks.add(term);
            await state.pending?.future;
            return ReadResult(
              data: [
                for (final i in [7, 8])
                  Week(
                    term: term,
                    serialNumber: i,
                    curWeek: i == 7,
                    startDate: '',
                    endDate: '',
                    name: '第 $i 周',
                  ),
              ],
            );
          },
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.schedule);
  expect(find.text('原课表'), findsOneWidget);
  return state;
}

class _ScheduleFixture {
  final client = FakeBridgeSessionClient();
  late final store = fixtureStore(client);
  final weeks = <String>[];
  final businessEpoch = ValueNotifier(0), readEpoch = ValueNotifier(0);
  Completer<void>? pending;
  Future<void> openWeeks(WidgetTester tester) async {
    await tester.tap(find.text('第 7 周'));
    await tester.pumpAndSettle();
  }
}
