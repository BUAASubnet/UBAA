import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/shared/layout/refresh_shortcuts.dart';
import 'package:ubaa_app/src/ui/shared/refresh.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

void main() {
  testWidgets('缓存功能页的 Cmd+R 在请求期间显示顶栏刷新', (tester) async {
    final gate = Completer<void>();
    await mount(
      tester,
      FeatureId.exam,
      FeatureLoadStatus.success,
      () => gate.future,
      platform: TargetPlatform.macOS,
    );
    await _refreshKey(tester, LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 450));
    expect(
      tester.widget<UiSyncStatus>(find.byType(UiSyncStatus).first).activity,
      SyncActivity.userRefreshing,
    );
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('输入框聚焦时刷新快捷键交由编辑控件处理', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: withRefreshShortcuts(
            const TextField(autofocus: true),
            () async {
              calls++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText))
          .focusNode
          .hasPrimaryFocus,
      isTrue,
    );
    await _refreshKey(tester, LogicalKeyboardKey.controlLeft);
    expect(calls, 0);
  });

  testWidgets('首页刷新共享同一请求并显示顶栏刷新状态', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: ShellFixture(
          initialDestination: UiDestination.home,
          snapshots: const {
            FeatureId.schedule: FeatureSnapshot(
              feature: FeatureId.schedule,
              status: FeatureLoadStatus.success,
            ),
          },
          onRefreshHome: () {
            calls++;
            return gate.future;
          },
        ).build(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 450));
    final pending = tester.widget<HomeView>(find.byType(HomeView)).onRefresh();
    await _refreshKey(tester, LogicalKeyboardKey.metaLeft);
    await tester.pump(const Duration(milliseconds: 450));
    expect(calls, 1);
    expect(
      tester.widget<UiSyncStatus>(find.byType(UiSyncStatus).first).activity,
      SyncActivity.userRefreshing,
    );
    gate.complete();
    await pending;
    await tester.pump(const Duration(milliseconds: 450));
    expect(
      tester.widget<UiSyncStatus>(find.byType(UiSyncStatus).first).activity,
      SyncActivity.idle,
    );
  });

  testWidgets('学习页连续快捷键刷新合并为一次', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: ShellFixture(
          initialDestination: UiDestination.study,
          onRefreshCourseHub: () {
            calls++;
            return gate.future;
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    await _refreshKey(tester, LogicalKeyboardKey.metaLeft);
    await _refreshKey(tester, LogicalKeyboardKey.metaLeft);
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
  });

  for (final platform in [TargetPlatform.macOS, TargetPlatform.windows]) {
    testWidgets('桌面快捷键沿当前查询刷新：$platform', (tester) async {
      var calls = 0;
      await mount(
        tester,
        FeatureId.exam,
        FeatureLoadStatus.success,
        () async => calls++,
        platform: platform,
      );
      final modifier = platform == TargetPlatform.macOS
          ? LogicalKeyboardKey.metaLeft
          : LogicalKeyboardKey.controlLeft;
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
      await tester.sendKeyUpEvent(modifier);
      await tester.pumpAndSettle();
      expect(calls, 1);
    });
  }
  for (final (feature, status) in [
    (FeatureId.exam, FeatureLoadStatus.success),
    (FeatureId.exam, FeatureLoadStatus.empty),
    (FeatureId.exam, FeatureLoadStatus.failure),
    (FeatureId.schedule, FeatureLoadStatus.success),
    (FeatureId.ygdk, FeatureLoadStatus.success),
  ]) {
    testWidgets('${feature.title} ${status.name} 移动端下拉沿原刷新入口', (tester) async {
      var calls = 0;
      await mount(tester, feature, status, () async => calls++);
      await tester.dragFrom(const Offset(190, 220), const Offset(0, 330));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('iOS 空内容也能下拉刷新', (tester) async {
    var calls = 0;
    await mount(
      tester,
      FeatureId.exam,
      FeatureLoadStatus.empty,
      () async => calls++,
      platform: TargetPlatform.iOS,
    );
    await tester.dragFrom(const Offset(190, 220), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('横向表格内纵向下拉可刷新，横向拖动不触发', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PullToRefresh(
            onRefresh: () async => calls++,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: 1200,
                height: 500,
                child: ListView(children: const [Text('合成表格')]),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.dragFrom(const Offset(180, 180), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.dragFrom(const Offset(180, 180), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('内嵌纵向列表下拉不误触整页刷新', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PullToRefresh(
            onRefresh: () async => calls++,
            child: ListView(
              children: [
                SizedBox(
                  height: 200,
                  child: ListView(
                    children: const [
                      SizedBox(height: 400, child: Text('内嵌列表')),
                    ],
                  ),
                ),
                const SizedBox(height: 900),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.dragFrom(const Offset(180, 70), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(calls, 0);
    await tester.dragFrom(const Offset(180, 300), const Offset(0, 250));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('内嵌 SelectableText 不继承强制可滚且不拦截外层列表滑动', (tester) async {
    var calls = 0;
    final body = List.generate(40, (i) => '第 ${i + 1} 行可复制长文本内容').join('\n');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PullToRefresh(
            onRefresh: () async => calls++,
            child: ListView(
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(body),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(ListView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    await tester.dragFrom(const Offset(180, 300), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(position.pixels, greaterThan(200));
    await tester.dragFrom(const Offset(180, 200), const Offset(0, 300));
    await tester.pumpAndSettle();
    expect(position.pixels, 0);
    await tester.dragFrom(const Offset(180, 200), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(calls, 1);
  });
  testWidgets('下拉进行中再次下拉只发一次读取', (tester) async {
    var calls = 0;
    final gate = Completer<void>();
    await mount(tester, FeatureId.exam, FeatureLoadStatus.success, () {
      calls++;
      return gate.future;
    });
    await tester.dragFrom(const Offset(190, 220), const Offset(0, 330));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.dragFrom(const Offset(190, 220), const Offset(0, 330));
    await tester.pump();
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
  });
}

Future<void> mount(
  WidgetTester tester,
  FeatureId feature,
  FeatureLoadStatus status,
  Future<void> Function() refresh, {
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = FakeBridgeSessionClient();
  final store = fixtureStore(client);
  final target = switch (feature) {
    FeatureId.schedule => CoreSlotId.scheduleWeek,
    FeatureId.ygdk => CoreSlotId.ygdk,
    _ => CoreSlotId.exams,
  };
  client.onFetchCoreSlot = (id, force, _) async {
    if (force) {
      expect(id, target);
      await refresh();
    }
    if (id == CoreSlotId.exams && status == FeatureLoadStatus.failure) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    if (id == CoreSlotId.exams && status == FeatureLoadStatus.success) {
      return fixtureExams;
    }
    return client.defaultCoreValue(id);
  };
  if (feature == FeatureId.schedule) seedSchedule(store, fixtureWeek('合成短列表'));
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: AccountScopeScope(
        controls: AccountScopeControls(
          scope: feature == FeatureId.hangzhouCgyy
              ? const AccountScope(campusPreference: CampusPreference.hangzhou)
              : initialAccountScope,
        ),
        child: ShellFixture(
          initialDestination: UiDestination.forFeature(feature),
          user: const UserSummary(username: 'synthetic-refresh'),
          store: store,
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, feature);
}

Future<void> _refreshKey(
  WidgetTester tester,
  LogicalKeyboardKey modifier,
) async {
  await tester.sendKeyDownEvent(modifier);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
  await tester.sendKeyUpEvent(modifier);
}
