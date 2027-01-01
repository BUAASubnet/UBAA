import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/bhpan/view.dart';
import 'interaction/support.dart' show openPlace;
import 'support.dart';
import '../support/home_shell_harness.dart';

void main() {
  testWidgets('同账号服务重建重新取得目录句柄并保留所在路径', (tester) async {
    Future<void> mount(Files service) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BhpanView(
            access: BhpanAccess(service: service),
            scopeKey: 'same-account',
          ),
        ),
      ),
    );
    await mount(Files());
    await tester.pumpAndSettle();
    await tester.tap(find.text('课程资料'));
    await tester.pumpAndSettle();
    final next = _ReboundFiles();
    await mount(next);
    await tester.pumpAndSettle();
    expect(next.reads.map((q) => q.target), [null, 'new-root', 'new-folder']);
    expect(find.text('课程资料'), findsOneWidget);
    expect(find.text('报告.txt'), findsOneWidget);
  });

  testWidgets('校园入口与我的云盘空间指标打开同一云盘服务', (tester) async {
    tester.view.physicalSize = const Size(500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final files = Files();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          bhpanService: files,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('云盘'));
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.arrow_back).first);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.me.index),
    );
    await tester.pumpAndSettle();
    final metric = find.byKey(const ValueKey('me-metric-cloud'));
    await tester.ensureVisible(metric);
    await tester.tap(metric);
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);
    expect(
      files.reads.where((q) => q.view == BhpanReadView.personalRoot).length,
      1,
    );
    expect(
      files.reads
          .where((q) => q.view == BhpanReadView.directory && q.target == 'root')
          .length,
      2,
    );
  });

  testWidgets('云盘回收站子页内执行恢复写入仍通过归属校验', (tester) async {
    tester.view.physicalSize = const Size(500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final files = _RecycleFiles();
    final requests = <BhpanMutation>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          bhpanService: files,
          onBhpanWrite: (request) async {
            requests.add(request);
            return const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '已恢复',
            );
          },
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('云盘'));
    await tester.pumpAndSettle();
    await openPlace(tester, '回收站');
    expect(find.text('回收站'), findsOneWidget);
    await tester.tap(find.text('报告.txt').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '恢复'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '恢复'));
    await tester.pumpAndSettle();
    expect(requests.map((r) => (r.kind, r.target)), [
      (BhpanMutationKind.restore, 'deleted-file'),
    ]);
  });

  testWidgets('云盘子目录打开底部弹窗时返回先关弹窗不退出子目录', (tester) async {
    tester.view.physicalSize = const Size(500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          bhpanService: Files(),
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('云盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('课程资料'));
    await tester.pumpAndSettle();
    expect(find.text('这个文件夹是空的'), findsOneWidget);
    showModalBottomSheet<void>(
      context: tester.element(find.byType(BhpanView)),
      builder: (_) => const SizedBox(height: 120, child: Text('云盘临时弹层')),
    );
    await tester.pumpAndSettle();
    expect(find.text('云盘临时弹层'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('云盘临时弹层'), findsNothing);
    expect(find.text('这个文件夹是空的'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('课程资料'), findsOneWidget);
  });

  testWidgets('校园与我的跨标签同时打开云盘时各自路由独立处理逐级返回不串台', (tester) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.campus,
          bhpanService: Files(),
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    // 在「校园」打开云盘并进入子目录「课程资料」。
    await tester.tap(find.text('云盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('课程资料'));
    await tester.pumpAndSettle();
    expect(find.text('这个文件夹是空的'), findsOneWidget);

    // 切到「我的」打开第二个云盘实例（停留在根目录），随后关闭它。
    await tester.tap(find.text('synthetic'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('me-metric-cloud')));
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('me-metric-cloud')), findsOneWidget);

    // 切回「校园」：此前进入子目录的云盘实例返回应先退回云盘根目录，而不是直接退出云盘。
    await tester.tap(find.widgetWithText(ListTile, '校园'));
    await tester.pumpAndSettle();
    expect(find.text('这个文件夹是空的'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);
  });
}

class _RecycleFiles extends Files {
  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    if (query.view != BhpanReadView.recycle) return super.read(query);
    reads.add(query);
    return page([
      const BhpanItem(
        handle: 'deleted-file',
        name: '报告.txt',
        kind: BhpanItemKind.file,
        scope: BhpanScope.recycle,
      ),
    ]);
  }

  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) async =>
      BhpanRecycleListPage(
        items: start == 0
            ? const [
                BhpanItem(
                  handle: 'deleted-file',
                  name: '报告.txt',
                  kind: BhpanItemKind.file,
                  scope: BhpanScope.recycle,
                ),
              ]
            : const [],
        start: start,
        limit: limit,
        hasMore: false,
      );
}

class _ReboundFiles extends Files {
  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    reads.add(query);
    if (query.view == BhpanReadView.personalRoot)
      return page([
        const BhpanItem(
          handle: 'new-root',
          name: '个人文档库',
          kind: BhpanItemKind.folder,
          scope: BhpanScope.personal,
        ),
      ]);
    if (query.target == 'new-root')
      return page([
        const BhpanItem(
          handle: 'new-folder',
          name: '课程资料',
          kind: BhpanItemKind.folder,
          scope: BhpanScope.personal,
        ),
      ]);
    if (query.target == 'new-folder') return page([file]);
    throw StateError('旧客户端句柄已失效');
  }
}
