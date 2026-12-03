import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/shared/sync_status.dart';

void main() {
  testWidgets('刚更新时保持安静，十分钟后重建显示更新时间', (tester) async {
    Future<void> mount(Duration age) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiSyncStatus(busy: false, updatedAt: clock.now().subtract(age)),
        ),
      ),
    );
    await mount(const Duration(minutes: 9));
    await tester.pumpAndSettle();
    expect(find.textContaining('更新于'), findsNothing);
    await mount(const Duration(minutes: 10));
    await tester.pumpAndSettle();
    expect(find.textContaining('更新于'), findsOneWidget);
  });

  test('iOS、Android 和 OHOS 使用触屏刷新，桌面保留按钮', () {
    for (final name in ['iOS', 'android', 'ohos']) {
      expect(uiIsTouchPlatformName(name), isTrue);
    }
    for (final name in ['macOS', 'windows', 'linux']) {
      expect(uiIsTouchPlatformName(name), isFalse);
    }
  });
  testWidgets('短请求不闪烁，持续请求延迟显示并在结束后恢复时间', (tester) async {
    final updatedAt = DateTime(2026, 10, 31, 9, 30);
    Future<void> mount(bool busy) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiSyncStatus(busy: busy, updatedAt: updatedAt),
        ),
      ),
    );
    await withClock(
      Clock.fixed(updatedAt.add(const Duration(minutes: 30))),
      () async {
        await mount(true);
        await tester.pump(const Duration(milliseconds: 399));
        expect(find.text('更新中'), findsNothing);
        await mount(false);
        await tester.pump(const Duration(milliseconds: 401));
        expect(find.text('更新中'), findsNothing);
        await mount(true);
        await tester.pump(const Duration(milliseconds: 400));
        expect(find.text('更新中'), findsOneWidget);
        await mount(false);
        await tester.pumpAndSettle();
        expect(find.textContaining('09:30'), findsOneWidget);
      },
    );
  });
  testWidgets('首次读取没有更新时间时更早显示更新中', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(home: Scaffold(body: UiSyncStatus(busy: true))),
    );
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.text('更新中'), findsNothing, reason: '缓存秒开时不闪现');
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('更新中'), findsOneWidget);
  });
  testWidgets('主动刷新立即反馈且阻止按钮重复提交', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiSyncStatus(
            busy: false,
            onRefresh: () {
              calls++;
              return gate.future;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    expect(find.text('更新中'), findsOneWidget);
    await tester.tap(find.byTooltip('刷新'));
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('UiSyncStatus 所在子树 TickerMode 关闭时暂停定时器与转圈，恢复后正常计时', (
    tester,
  ) async {
    Future<void> mount(bool enabled) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: enabled,
            child: const UiSyncStatus(busy: true),
          ),
        ),
      ),
    );

    await mount(false);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('更新中'), findsNothing);

    await mount(true);
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.text('更新中'), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.text('更新中'), findsOneWidget);

    await mount(false);
    await tester.pump();
    expect(find.text('更新中'), findsNothing);
  });
}
