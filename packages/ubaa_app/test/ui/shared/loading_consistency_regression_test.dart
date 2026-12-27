import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/navigation/content.dart';
import 'package:ubaa_app/src/ui/shared/layout/sub_page_scaffold.dart';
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
import 'package:ubaa_app/src/ui/shared/place_memory.dart';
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

  testWidgets('整页 LoadingPlaceholder 即使被外层误包 Center 依然贴顶不居中', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: LoadingPlaceholder())),
      ),
    );
    await tester.pump();

    final rect = tester.getRect(find.byType(LinearProgressIndicator));
    expect(rect.height, closeTo(4.0, 0.5));
    expect(rect.top, lessThan(24), reason: '整页 LoadingPlaceholder 必须贴顶，不能居中');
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

  testWidgets('UiStatePanel.noMatches 默认展示搜索空态图标并在提供 onReset 时展示重置筛选按钮', (
    tester,
  ) async {
    var resetCount = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UiStatePanel.noMatches(
            title: '没有匹配的记录',
            detail: '尝试调整搜索词',
            onReset: () => resetCount++,
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.search_off_rounded), findsOneWidget);
    expect(find.text('没有匹配的记录'), findsOneWidget);
    expect(find.text('重置筛选'), findsOneWidget);
    await tester.tap(find.text('重置筛选'));
    expect(resetCount, 1);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: UiStatePanel.noMatches(title: '无结果')),
      ),
    );
    expect(find.byIcon(Icons.search_off_rounded), findsOneWidget);
    expect(find.text('重置筛选'), findsNothing);
  });

  testWidgets('UiSubPageScaffold 提供滚动分割线与顶部同步进度条协调', (tester) async {
    var showBodyBar = true;
    var headerBusy = true;
    late StateSetter setHostState;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            setHostState = setState;
            return UiSubPageScaffold(
              appBar: AppBar(
                title: const Text('独立子页'),
                actions: [
                  UiSyncStatus(
                    activity: headerBusy
                        ? SyncActivity.userRefreshing
                        : SyncActivity.idle,
                  ),
                ],
              ),
              body: showBodyBar
                  ? const LoadingPlaceholder()
                  : ListView.builder(
                      itemCount: 40,
                      itemBuilder: (_, i) =>
                          SizedBox(height: 48, child: Text('条目 $i')),
                    ),
            );
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('subpage-sync-progress')), findsNothing);

    setHostState(() => showBodyBar = false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(find.byKey(const ValueKey('subpage-sync-progress')), findsOneWidget);

    setHostState(() => headerBusy = false);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.byKey(const ValueKey('subpage-sync-progress')), findsNothing);
    expect(
      find.byKey(const ValueKey('subpage-header-scrolled-divider')),
      findsNothing,
    );

    await tester.drag(find.byType(ListView), const Offset(0, -200));
    await tester.pump();
    expect(
      find.byKey(const ValueKey('subpage-header-scrolled-divider')),
      findsOneWidget,
    );
  });

  testWidgets('校园服务二级页在主壳桌面端统一由顶栏 UiSyncStatus 接管刷新并支持 Cmd+R', (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var reads = 0;
    const snapshot = DormitorySnapshot(
      dormitory: DormitoryInfo(
        campus: '学院路校区',
        area: '南区',
        building: '1号楼',
        floor: '3层',
        room: '301',
        bed: '1号床',
        bedCode: 'B1-301-1',
      ),
      meters: [],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          dormitoryRead: () async {
            reads++;
            return const ReadResult(data: snapshot);
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('宿舍查询'));
    await tester.pumpAndSettle();
    expect(reads, 1);

    // 顶栏接管桌面刷新按钮，正文不再画孤岛刷新按钮（整个界面仅 1 枚刷新按钮且位于 AppBar 内）。
    final allRefresh = find.byIcon(Icons.refresh);
    expect(allRefresh, findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.byKey(const ValueKey('sync-refresh')),
      ),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('sync-refresh')));
    await tester.pumpAndSettle();
    expect(reads, 2);

    // Cmd+R 快捷键触发当前校园服务页刷新。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(reads, 3);
  });

  testWidgets('UiSubPageScaffold 在 1280px 宽屏下顶栏居中限宽并与正文对齐', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        home: UiSubPageScaffold(
          maxWidth: 840,
          appBar: AppBar(title: const Text('限宽子页')),
          body: const SizedBox.expand(key: ValueKey('subpage-body-box')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final appBarRect = tester.getRect(find.byType(AppBar));
    final bodyRect = tester.getRect(
      find.byKey(const ValueKey('subpage-body-box')),
    );
    expect(appBarRect.width, closeTo(840, 0.5));
    expect(appBarRect.left, closeTo(bodyRect.left, 0.5));
    expect(appBarRect.right, closeTo(bodyRect.right, 0.5));
  });

  testWidgets('双开同一校园服务时同步槽按路由隔离，且压入子路由后按 Cmd+R 不刷新后台页', (tester) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var reads = 0;
    const snapshot = DormitorySnapshot(
      dormitory: DormitoryInfo(
        campus: '学院路校区',
        area: '南区',
        building: '1号楼',
        floor: '3层',
        room: '301',
        bed: '1号床',
        bedCode: 'B1-301-1',
      ),
      meters: [],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          placePreferences: const {UiPlaceKeys.homeShortcuts: 'dormitory'},
          dormitoryRead: () async {
            reads++;
            return const ReadResult(data: snapshot);
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 在「校园」打开宿舍查询实例 A。
    await tester.tap(find.text('宿舍查询'));
    await tester.pumpAndSettle();
    expect(reads, 1);

    // 2. 切到「首页」打开第二个宿舍查询实例 B，随后关闭实例 B。
    await tester.tap(find.widgetWithText(ListTile, '首页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('宿舍'));
    await tester.pumpAndSettle();
    expect(reads, 2);
    await tester.tap(find.byTooltip('返回').last);
    await tester.pumpAndSettle();

    // 3. 切回「校园」：实例 A 的同步状态未被实例 B 关闭误注销，顶栏按钮与 Cmd+R 均正常刷新。
    await tester.tap(find.widgetWithText(ListTile, '校园'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '宿舍查询'), findsOneWidget);
    final refreshBtn = find.byKey(const ValueKey('sync-refresh'));
    expect(refreshBtn, findsOneWidget);
    await tester.tap(refreshBtn);
    await tester.pumpAndSettle();
    expect(reads, 3);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(reads, 4);

    // 4. 在实例 A 的导航栈上再 push 一个独立子页（模拟详情/写信页），Cmd+R 不应刷新后台宿舍查询。
    final navContext = tester.element(find.textContaining('301').first);
    unawaited(
      Navigator.of(navContext).push<void>(
        MaterialPageRoute<void>(
          builder: (_) => UiSubPageScaffold(
            appBar: AppBar(title: const Text('子页详情')),
            body: const Center(child: Text('详情正文')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('详情正文'), findsOneWidget);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(reads, 4);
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
