import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart';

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
    expect(find.byKey(const ValueKey('sync-busy')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    await tester.tap(find.byTooltip('刷新'));
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(find.byType(IconButton)).onPressed,
      isNotNull,
    );
  });

  testWidgets('UiSyncStatus 所在子树 TickerMode 关闭时暂停定时器与进度，恢复后正常计时', (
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
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);

    await mount(true);
    await tester.pump(const Duration(milliseconds: 149));
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);
    await tester.pump(const Duration(milliseconds: 1));
    expect(find.byKey(const ValueKey('sync-busy')), findsOneWidget);

    await mount(false);
    await tester.pump();
    expect(find.byKey(const ValueKey('sync-busy')), findsNothing);
  });
}
