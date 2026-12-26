import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/navigation/content.dart';
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_test_support/navigation.dart';
import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';
import 'package:ubaa_app/src/ui/common/state_panel.dart';
import 'package:ubaa_app/src/ui/features/cloud_print/access.dart';
import 'package:ubaa_app/src/ui/features/cloud_print/view.dart';
import 'package:ubaa_app/src/ui/features/health_cloud/switches.dart';
import 'package:ubaa_app/src/ui/features/health_cloud/view.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart';

void main() {
  testWidgets('图书馆云打印加载进度条贴顶而非居中，空列表渲染统一状态面板', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pending = Completer<List<PrintDocument>>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CloudPrintView(
            access: CloudPrintAccess(
              service: _PendingPrintService(pending.future),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final bar = find.byType(LoadingPlaceholder);
    expect(bar, findsOneWidget);
    final topY = tester.getTopLeft(bar).dy;
    expect(topY, lessThan(200), reason: '云打印加载条必须贴顶，不能居中在 844px 视口中间');

    pending.complete(const []);
    await tester.pumpAndSettle();
    expect(find.byType(UiStatePanel), findsOneWidget);
    expect(find.text('暂无待打印任务'), findsOneWidget);
  });

  testWidgets('健康云首次加载进度条贴顶对齐且暂不悬空显示底部切换条', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final pending = Completer<ReadResult<HealthCloudPage>>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HealthCloudView(read: (_) => pending.future)),
      ),
    );
    await tester.pump();

    final bar = find.byType(LoadingPlaceholder);
    expect(bar, findsOneWidget);
    expect(tester.getTopLeft(bar).dy, lessThan(24));
    expect(find.byType(HealthCloudSwitch), findsNothing);
  });

  for (final activity in [
    SyncActivity.initialLoading,
    SyncActivity.userRefreshing,
  ]) {
    testWidgets('功能页无缓存 $activity 时顶栏不与正文进度条重复转圈', (tester) async {
      final store = fixtureStore();
      await tester.pumpWidget(
        MaterialApp(
          home: ShellFixture(
            store: store,
            initialDestination: UiDestination.study,
          ).build(),
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.exam);
      store.exams.value = SlotState(activity: activity);
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.byType(LoadingPlaceholder), findsOneWidget);
      final syncWidget = tester.widget<UiSyncStatus>(find.byType(UiSyncStatus));
      expect(syncWidget.activity, SyncActivity.idle);
      expect(find.text('更新中'), findsNothing);
    });
  }

  testWidgets('LoadingPlaceholder 无论是否 compact 在 Expanded 紧约束下都保持 4px 顶对齐', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final compact in const <bool>[false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            appBar: AppBar(title: const Text('云盘')),
            body: Column(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                    child: LoadingPlaceholder(compact: compact),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();

      final rect = tester.getRect(find.byType(LinearProgressIndicator));
      expect(rect.height, closeTo(4.0, 0.5));
      expect(rect.top, lessThan(140));
    }
  });

  testWidgets('同一面板内正文存在 LoadingPlaceholder 时不叠加顶部进度条，正文消失后切为顶部线性进度条', (
    tester,
  ) async {
    var showBodyBar = true;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return Scaffold(
              body: uiShellPane(
                maxWidth: 1040,
                wide: false,
                header: AppBar(
                  title: const Text('测试'),
                  actions: const [
                    UiSyncStatus(activity: SyncActivity.userRefreshing),
                  ],
                ),
                body: showBodyBar
                    ? const LoadingPlaceholder()
                    : const Text('正文已加载'),
              ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.byKey(const ValueKey('shell-sync-progress')), findsNothing);
    expect(find.text('更新中'), findsNothing);

    setHostState(() => showBodyBar = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.byKey(const ValueKey('shell-sync-progress')), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('更新中'), findsNothing);
  });
}

final class _PendingPrintService implements CloudPrintService {
  _PendingPrintService(this._documents);
  final Future<List<PrintDocument>> _documents;

  @override
  bool get isCurrent => true;

  @override
  Future<List<PrintDocument>> documents({required bool scans}) => _documents;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
