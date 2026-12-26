import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show BykcCoursesKey, BykcCourseDetailKey, BykcChosenDetailKey, CoreSlotId;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/bykc/data.dart';

void main() {
  testWidgets('课程列表选课和确认退选后刷新原列表，不跳详情或已选页', (tester) async {
    final backend = await _open(tester, chosen: false);
    Finder action(String label) => find.descendant(
      of: find.widgetWithText(Card, '合成课程 1'),
      matching: find.widgetWithText(
        label == '选课' ? FilledButton : OutlinedButton,
        label,
      ),
    );
    await tapVisible(tester, action('选课'));
    expect(backend.commitCalls, 1);
    expect(backend.selections[101], isTrue);
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
    expect(backend.boyaReads.last, isA<BykcCoursesKey>());
    await tapVisible(tester, action('退选'));
    expect(backend.commitCalls, 1);
    await tapVisible(tester, find.text('确认退选'));
    expect(backend.commitCalls, 2);
    expect(backend.selections[101], isFalse);
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
    expect(
      backend.boyaReads.where((query) => query is BykcCourseDetailKey),
      isEmpty,
    );
    expect(action('选课'), findsOneWidget);
  });
  testWidgets('已选博雅详情确认退选后移除记录并保留返回路径', (tester) async {
    final backend = await _open(tester);
    final count = backend.boyaReads.length;
    await tapVisible(tester, find.widgetWithText(Card, '合成已选课 1'));
    expect(find.widgetWithText(AppBar, '课程详情'), findsOneWidget);
    expect(backend.boyaReads, hasLength(count + 1));
    expect(backend.boyaReads.last, isA<BykcChosenDetailKey>());
    expect((backend.boyaReads.last as BykcChosenDetailKey).courseId, 101);
    expect(find.text('合成课程联系人'), findsOneWidget);
    await tapVisible(tester, find.widgetWithText(OutlinedButton, '退选'));
    expect(backend.preparedBoya, isEmpty);
    await tapVisible(tester, find.text('确认退选'));
    expect(backend.preparedBoya, [
      (WriteOperation.bykcDeselectCourse, 101, null),
    ]);

    expect(find.widgetWithText(AppBar, '课程详情'), findsOneWidget);
    expect(find.text('上课信息'), findsNothing);
    await tapVisible(tester, find.byTooltip('返回'));
    expect(find.widgetWithText(Card, '合成已选课 1'), findsNothing);
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
    expect(backend.commitCalls, 1);
  });
  testWidgets('详情选课后返回原课程列表', (tester) async {
    final backend = await _open(tester, chosen: false);
    await tapVisible(tester, find.widgetWithText(Card, '合成课程 1'));
    await tapVisible(tester, find.widgetWithText(OutlinedButton, '选课'));
    expect(backend.commitCalls, 1);
    await tapVisible(tester, find.byTooltip('返回'));
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
    expect(find.widgetWithText(Card, '合成课程 1'), findsOneWidget);
  });
  testWidgets('已选记录刷新为空后详情和返回列表都不能复活旧动作', (tester) async {
    final backend = await _open(tester);
    await tapVisible(tester, find.widgetWithText(Card, '合成已选课 1'));
    backend.emptyNext = true;
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    await shell.host.store!.refreshDynamicSlot<
      ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>
    >(const BykcChosenDetailKey(101), userInitiated: true, forceRefresh: true);
    backend.emptyNext = true;
    await shell.host.store!.refreshCoreSlot(
      CoreSlotId.bykcChosen,
      userInitiated: true,
      forceRefresh: true,
    );
    await tester.pumpAndSettle();
    expect(find.text('退选'), findsNothing);
    await tapVisible(tester, find.byTooltip('返回'));
    expect(find.widgetWithText(Card, '合成已选课 1'), findsNothing);
    expect(backend.preparedBoya, isEmpty);
    expect(backend.commitCalls, 0);
  });
}

Future<BoyaTrace> _open(WidgetTester tester, {bool chosen = true}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final backend = BoyaTrace();
  await tester.pumpWidget(
    UbaaFlutterApp(
      preferenceValues: acceptedPrivacyPreferences(),
      backend: createBoyaAdapter(trace: backend),
      credentialVault: MemoryCredentialVault(),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(
          id: 'synthetic',
          username: 'synthetic',
        ),
      ),
      initialDestination: UiDestination.study,
    ),
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.widgetWithText(Card, FeatureId.bykc.title));
  if (chosen) {
    await tapVisible(
      tester,
      find.descendant(
        of: find.byType(SegmentedButton<BykcTab>),
        matching: find.text('已选'),
      ),
    );
  }
  return backend;
}
