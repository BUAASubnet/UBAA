import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show CgyyDayKey, CgyyOrdersKey;
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/cgyy/data.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets('移动端直接选择时段和清空不增加读取', (tester) async {
    final backend = await _open(tester);
    final count = backend.roomReads.length;
    await tapVisible(tester, _slot('合成研讨室 1', '08:00–09:00'));
    expect(find.text('已选'), findsOneWidget);
    await tapVisible(tester, find.text('清空选择'));
    expect(find.text('下一步'), findsNothing);
    expect(backend.roomReads.length, count);
  });
  testWidgets('研讨室长表滚到底仍保留时段表头', (tester) async {
    await _open(tester, state: 'many');
    await tapVisible(tester, find.text('只看可预约'));
    final header = find.byKey(const ValueKey('cgyy-time-header-scroll'));
    final before = tester.getTopLeft(header);
    final body = find.byKey(const ValueKey('cgyy-time-body-scroll'));
    for (var i = 0; i < 12 && find.text('合成研讨室 42').evaluate().isEmpty; i++) {
      await tester.drag(body, const Offset(0, -600));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(find.text('合成研讨室 42'));
    await tester.pumpAndSettle();
    expect(header.hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(header), before);
    final heading = find.byKey(const ValueKey('cgyy-time-header-scroll'));
    await tester.drag(heading, const Offset(-180, 0));
    await tester.pumpAndSettle();
    final a = tester.widget<SingleChildScrollView>(heading).controller!;
    final b = tester.widget<SingleChildScrollView>(body).controller!;
    expect(a.offset, greaterThan(0));
    expect(b.offset, closeTo(a.offset, .01));
    expect(find.text('合成研讨室 42').hitTestable(), findsOneWidget);
    final previous = b.offset;
    await tester.drag(
      find
          .byWidgetPredicate(
            (widget) =>
                widget is Semantics &&
                (widget.properties.label?.startsWith('合成研讨室 42 ') ?? false),
          )
          .hitTestable()
          .first,
      const Offset(180, 0),
    );
    await tester.pumpAndSettle();
    expect(b.offset, lessThan(previous));
    expect(a.offset, closeTo(b.offset, .01));
  });

  testWidgets('预约记录滚动续载保留零基请求，刷新从首页重新开始', (tester) async {
    final backend = await _open(tester, state: 'paged');
    final before = backend.roomReads.length;
    await tapVisible(tester, find.text('我的预约'));
    expect((backend.roomReads.last as CgyyOrdersKey).page, 0);
    final scroll = find
        .descendant(
          of: find.byType(ListView).last,
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('主题：连续订单144'),
      600,
      scrollable: scroll,
      maxScrolls: 100,
    );
    final reads = backend.roomReads
        .skip(before)
        .whereType<CgyyOrdersKey>()
        .toList();
    expect(reads.map((q) => q.page), [0, 1, 2]);
    await tapVisible(tester, find.byTooltip('刷新当前查询'));
    expect((backend.roomReads.last as CgyyOrdersKey).page, 0);
    expect(find.text('主题：连续订单101'), findsOneWidget);
    expect(backend.commitCalls, 0);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('研讨室隐藏后首页仅刷新待办订单，不重读站点或扩展日期空间', (tester) async {
    final backend = await _open(tester, width: 1280);
    await tapVisible(tester, find.byIcon(Icons.home_outlined));
    final before = backend.roomReads.length;
    await tapVisible(tester, find.byTooltip('刷新'));
    expect(backend.roomReads.skip(before), [isA<CgyyOrdersKey>()]);
    expect((backend.roomReads.last as CgyyOrdersKey).page, 0);
    expect((backend.roomReads.last as CgyyOrdersKey).size, 20);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('研讨室换日期清掉旧选择和表单目标且不增加返回层级', (tester) async {
    final backend = await _open(tester);
    await tapVisible(tester, _slot('合成研讨室 1', '08:00–09:00'));
    expect(find.text('下一步'), findsOneWidget);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('cgyy-date-2026-09-05')),
    );
    expect(find.text('下一步'), findsNothing);
    expect((backend.roomReads.last as CgyyDayKey).siteId, 7);
    expect((backend.roomReads.last as CgyyDayKey).date, '2026-09-05');
    await tapVisible(tester, find.byTooltip('返回'));
    expect(find.widgetWithText(Card, FeatureId.cgyy.title), findsOneWidget);
    expect(backend.preparedRooms, isEmpty);
    expect(backend.commitCalls, 0);
  });
  testWidgets('研讨室明确空结果后刷新不复活已清掉的时段', (tester) async {
    final backend = await _open(tester);
    await tapVisible(tester, _slot('合成研讨室 1', '08:00–09:00'));
    backend.emptyNext = true;
    await tapVisible(tester, find.byTooltip('刷新当前查询'));
    expect(find.text('下一步'), findsNothing);
    await tapVisible(tester, find.byTooltip('刷新当前查询'));
    expect(find.text('下一步'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
  testWidgets('直接切换校区按原始站点读取且保留当前日期', (tester) async {
    final backend = await _open(tester);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('cgyy-date-2026-09-05')),
    );
    await tapVisible(tester, _slot('合成研讨室 1', '08:00–09:00'));
    await tapVisible(tester, find.byKey(const ValueKey('cgyy-campus-沙河')));
    expect((backend.roomReads.last as CgyyDayKey).siteId, 17);
    expect((backend.roomReads.last as CgyyDayKey).date, '2026-09-05');
    expect(find.text('下一步'), findsNothing);
    expect(backend.preparedRooms, isEmpty);
    expect(backend.commitCalls, 0);
  });
}

Future<RoomTrace> _open(
  WidgetTester tester, {
  double width = 402,
  String state = 'normal',
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final backend = RoomTrace();
  await tester.pumpWidget(
    UbaaFlutterApp(
      preferenceValues: acceptedPrivacyPreferences(),
      backend: createRoomAdapter(state: state, trace: backend),
      credentialVault: MemoryCredentialVault(),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'synthetic',
          username: 'synthetic',
        ),
      ),
      initialDestination: UiDestination.campus,
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.widgetWithText(Card, FeatureId.cgyy.title));
  return backend;
}

Finder _slot(String room, String time) => find.byWidgetPredicate(
  (widget) =>
      widget is Semantics &&
      (widget.properties.label?.startsWith('$room ') ?? false) &&
      (widget.properties.label?.contains(' $time ') ?? false),
);
