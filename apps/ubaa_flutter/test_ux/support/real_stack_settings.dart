import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'real_stack_app.dart';

/// 从页面已挂载的条目定位纵向列表，再滚动到可能尚未构建的目标。
Future<void> scrollToSettingsItem(
  WidgetTester tester, {
  required Finder from,
  required Finder target,
}) async {
  await pumpUntilReal(tester, () => from.hitTestable().evaluate().isNotEmpty);
  final list = Scrollable.of(tester.element(from), axis: Axis.vertical);
  await tester.scrollUntilVisible(
    target,
    300,
    scrollable: find.byElementPredicate((e) => e == list.context),
  );
  await tester.pump();
  expect(target.hitTestable(), findsOneWidget);
}

Future<void> openRealCacheSettings(WidgetTester tester) async {
  final settings = find.byKey(const ValueKey('me-settings'));
  await scrollToSettingsItem(
    tester,
    from: find.byKey(const ValueKey('me-profile')),
    target: settings,
  );
  await tester.tap(settings);
  // 缓存与统计在同一张卡中，挂载后才会开始异步读取 SQLite 占用。
  await scrollToSettingsItem(
    tester,
    from: find.byKey(const ValueKey('theme-mode')),
    target: find.text('本机缓存'),
  );
  await pumpUntilReal(
    tester,
    () => find.textContaining('已占用').hitTestable().evaluate().isNotEmpty,
    reason: '设置页应正常读取并展示真实加密 SQLite 缓存占用大小',
  );
}
