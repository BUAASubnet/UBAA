import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bhpan/location.dart';
import 'package:ubaa_app/src/ui/features/bhpan/selection.dart';
import 'package:ubaa_app/src/ui/shared/app_bar_slot.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/ui.dart';

import 'interaction/support.dart';
import 'support.dart';

const _secondFolder = BhpanItem(
  handle: 'folder-2',
  name: '实验目录',
  kind: BhpanItemKind.folder,
  scope: BhpanScope.personal,
);
const _nestedFile = BhpanItem(
  handle: 'nested-file',
  name: '课件.pdf',
  kind: BhpanItemKind.file,
  scope: BhpanScope.personal,
  bytes: 256,
);
const _secondFile = BhpanItem(
  handle: 'second-file',
  name: '实验数据.csv',
  kind: BhpanItemKind.file,
  scope: BhpanScope.personal,
  bytes: 512,
);
const _freshFile = BhpanItem(
  handle: 'fresh-file',
  name: '更新后的报告.txt',
  kind: BhpanItemKind.file,
  scope: BhpanScope.personal,
  bytes: 180,
);

class _ControlledFiles extends Files {
  BhpanItem rootItem = root;
  final Map<String, List<BhpanItem>> dirs = {
    'root': [folder, _secondFolder, file],
    'folder': [_nestedFile],
    'folder-2': [_secondFile],
  };
  final Set<String> invalidatedHandles = {};
  final Map<String, Completer<ReadResult<BhpanPage>>> dirGates = {};
  Completer<ReadResult<BhpanPage>>? personalRootGate;
  List<BhpanItem> recycleItems = const [
    BhpanItem(
      handle: 'deleted-1',
      name: '已删文件.txt',
      kind: BhpanItemKind.file,
      scope: BhpanScope.recycle,
    ),
  ];
  List<BhpanShare> shareList = const [
    BhpanShare(
      handle: 'share-1',
      title: '外链文档',
      expiresAt: bhpanNeverExpires,
      passwordRequired: false,
      limitedTimes: bhpanUnlimitedShareTimes,
      permissions: [BhpanPermission.display, BhpanPermission.download],
      canUpdate: true,
    ),
  ];

  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    reads.add(query);
    if (query.view == BhpanReadView.personalRoot) {
      if (personalRootGate case final gate?) return gate.future;
      return page([rootItem]);
    }
    if (query.view == BhpanReadView.recycle) {
      return page(recycleItems);
    }
    if (query.view == BhpanReadView.directory) {
      final target = query.target!;
      if (dirGates.remove(target) case final gate?) return gate.future;
      if (invalidatedHandles.contains(target)) {
        throw const UiError(
          code: UbaaErrorCode.invalidInput,
          title: '目录读取失败',
          message: '云盘目标已失效',
        );
      }
      return page(dirs[target] ?? const []);
    }
    return super.read(query);
  }

  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) async =>
      BhpanRecycleListPage(
        items: start == 0 ? recycleItems : const [],
        start: start,
        limit: limit,
        hasMore: false,
      );

  @override
  Future<List<BhpanShare>> shares({String? item}) async => shareList;
}

void main() {
  testWidgets('重进同一云盘服务立即展示缓存根目录并在后台静默刷新，失效句柄回退重读', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = _ControlledFiles();
    final syncSlot = ValueNotifier<Map<Object, UiUtilitySyncState>>(const {});
    addTearDown(syncSlot.dispose);

    Widget wrap(Widget child) => MaterialApp(
      theme: UbaaTheme.light().copyWith(platform: TargetPlatform.macOS),
      home: UiUtilitySyncScope(
        slot: syncSlot,
        child: Scaffold(body: child),
      ),
    );

    await tester.pumpWidget(
      wrap(BhpanView(access: BhpanAccess(service: files))),
    );
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);
    expect(syncSlot.value['bhpan']?.busy, isFalse);
    // 有 UiUtilitySyncScope 时不再在位置栏重复显示桌面刷新按钮。
    expect(
      find.descendant(
        of: find.byType(BhpanLocationBar),
        matching: find.byTooltip('刷新'),
      ),
      findsNothing,
    );

    // 退出云盘页面，同步状态随之注销。
    await tester.pumpWidget(wrap(const SizedBox.shrink()));
    await tester.pumpAndSettle();
    expect(syncSlot.value.containsKey('bhpan'), isFalse);

    // 同一服务重进：阻塞后台刷新以验证首帧直接展示缓存且无骨架闪屏。
    final refreshGate = Completer<ReadResult<BhpanPage>>();
    files.dirGates['root'] = refreshGate;
    final readsBeforeReenter = files.reads.length;

    await tester.pumpWidget(
      wrap(BhpanView(access: BhpanAccess(service: files))),
    );
    await tester.pump();

    expect(find.text('报告.txt'), findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(syncSlot.value['bhpan']?.busy, isTrue);
    expect(
      files.reads.skip(readsBeforeReenter).map((q) => (q.view, q.target)),
      [(BhpanReadView.directory, 'root')],
    );

    refreshGate.complete(page([folder, _secondFolder, file, _freshFile]));
    await tester.pumpAndSettle();
    expect(find.text('更新后的报告.txt'), findsOneWidget);
    expect(syncSlot.value['bhpan']?.busy, isFalse);

    // 再次退出，使旧根目录句柄失效后重进，验证自动清缓存并回退到 personalRoot 重读。
    await tester.pumpWidget(wrap(const SizedBox.shrink()));
    await tester.pumpAndSettle();

    files.invalidatedHandles.add('root');
    files.rootItem = const BhpanItem(
      handle: 'root-v2',
      name: '个人文档库',
      kind: BhpanItemKind.folder,
      scope: BhpanScope.personal,
    );
    files.dirs['root-v2'] = const [
      BhpanItem(
        handle: 'recovered-file',
        name: '失效回退文件.txt',
        kind: BhpanItemKind.file,
        scope: BhpanScope.personal,
      ),
    ];
    final readsBeforeFallback = files.reads.length;

    await tester.pumpWidget(
      wrap(BhpanView(access: BhpanAccess(service: files))),
    );
    await tester.pumpAndSettle();

    expect(
      files.reads.skip(readsBeforeFallback).map((q) => (q.view, q.target)),
      [
        (BhpanReadView.directory, 'root'),
        (BhpanReadView.personalRoot, null),
        (BhpanReadView.directory, 'root-v2'),
      ],
    );
    expect(find.text('失效回退文件.txt'), findsOneWidget);
    expect(find.text('文件夹读取失败'), findsNothing);
  });

  testWidgets('返回上级目录立即展示缓存内容且后台刷新期间仍可点击切换', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = _ControlledFiles();
    final back = BhpanBackHandle();
    addTearDown(back.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light().copyWith(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: BhpanView(
            backHandle: back,
            access: BhpanAccess(service: files),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 独立挂载（无 UiUtilitySyncScope）保留桌面刷新按钮。
    expect(
      find.descendant(
        of: find.byType(BhpanLocationBar),
        matching: find.byTooltip('刷新'),
      ),
      findsOneWidget,
    );

    // 进入子目录，再阻塞根目录回读，验证返回上级时立刻显示缓存且保持可交互。
    await tester.tap(find.text('课程资料'));
    await tester.pumpAndSettle();
    expect(find.text('课件.pdf'), findsOneWidget);

    final parentRefreshGate = Completer<ReadResult<BhpanPage>>();
    files.dirGates['root'] = parentRefreshGate;

    expect(back.handleBack(), isTrue);
    await tester.pump();
    await tester.pump();

    expect(find.text('报告.txt'), findsOneWidget);
    expect(find.text('实验目录'), findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);

    // 后台刷新尚未完成时直接点进另一个子目录，取消旧刷新。
    await tester.tap(find.text('实验目录'));
    await tester.pumpAndSettle();
    expect(find.text('实验数据.csv'), findsOneWidget);

    // 迟到的旧根目录刷新完成不得覆盖当前子目录。
    parentRefreshGate.complete(page([folder, _secondFolder, file, _freshFile]));
    await tester.pumpAndSettle();
    expect(find.text('实验数据.csv'), findsOneWidget);
    expect(find.text('更新后的报告.txt'), findsNothing);
  });

  testWidgets('回收站和分享管理未变更时关闭不重复刷新，变更后才刷新', (tester) async {
    final files = _ControlledFiles();
    await mountBhpan(
      tester,
      BhpanAccess(
        service: files,
        runWrite: (request, [_ = const BhpanWriteStyle()]) async =>
            const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '已完成',
            ),
      ),
    );
    int rootReadCount() => files.reads
        .where((q) => q.view == BhpanReadView.directory && q.target == 'root')
        .length;

    // 1. 打开回收站仅查看后关闭：不触发目录刷新。
    final beforeRecycleView = rootReadCount();
    await openPlace(tester, '回收站');
    expect(find.text('已删文件.txt'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootReadCount(), beforeRecycleView);

    // 2. 打开回收站执行恢复后关闭：触发目录刷新。
    await openPlace(tester, '回收站');
    await tester.tap(find.text('已删文件.txt'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '恢复'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootReadCount(), beforeRecycleView + 1);

    // 3. 打开分享管理仅查看后关闭：不触发目录刷新。
    final beforeSharesView = rootReadCount();
    await openPlace(tester, '分享管理');
    expect(find.text('外链文档'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootReadCount(), beforeSharesView);

    // 4. 打开分享管理取消分享后关闭：触发目录刷新。
    await openPlace(tester, '分享管理');
    await tester.tap(find.text('外链文档'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消分享'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(rootReadCount(), beforeSharesView + 1);
  });

  testWidgets('不同云盘服务实例隔离缓存，切换账号从空缓存开始', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final accountA = _ControlledFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: accountA)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    final accountBGate = Completer<ReadResult<BhpanPage>>();
    final accountB = _ControlledFiles()
      ..personalRootGate = accountBGate
      ..dirs['root'] = const [
        BhpanItem(
          handle: 'b-file',
          name: 'B账号文档.txt',
          kind: BhpanItemKind.file,
          scope: BhpanScope.personal,
        ),
      ];

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: accountB)),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('报告.txt'), findsNothing);
    expect(find.byType(LoadingPlaceholder), findsOneWidget);

    accountBGate.complete(page([root]));
    await tester.pumpAndSettle();
    expect(find.text('B账号文档.txt'), findsOneWidget);
    expect(find.text('报告.txt'), findsNothing);
  });

  testWidgets('scopeKey 变化时在同一服务实例上清空内存缓存', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = _ControlledFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(
            scopeKey: ('acc-1', 0),
            access: BhpanAccess(service: files),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    final rootGate = Completer<ReadResult<BhpanPage>>();
    files.personalRootGate = rootGate;
    files.dirs['root'] = const [_freshFile];
    final readsBefore = files.reads.length;

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(
            scopeKey: ('acc-1', 1),
            access: BhpanAccess(service: files),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('报告.txt'), findsNothing);
    expect(find.byType(LoadingPlaceholder), findsOneWidget);
    expect(files.reads.skip(readsBefore).map((q) => q.view), [
      BhpanReadView.personalRoot,
    ]);

    rootGate.complete(page([root]));
    await tester.pumpAndSettle();
    expect(find.text('更新后的报告.txt'), findsOneWidget);
  });

  testWidgets('缓存后台刷新期间手动下拉遇到失效句柄仍能清缓存并恢复', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = _ControlledFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: files)),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('报告.txt'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    final initialGate = Completer<ReadResult<BhpanPage>>();
    files.dirGates['root'] = initialGate;
    files.invalidatedHandles.add('root');
    files.rootItem = const BhpanItem(
      handle: 'root-v2',
      name: '个人文档库',
      kind: BhpanItemKind.folder,
      scope: BhpanScope.personal,
    );
    files.dirs['root-v2'] = const [
      BhpanItem(
        handle: 'recovered-file',
        name: '失效回退文件.txt',
        kind: BhpanItemKind.file,
        scope: BhpanScope.personal,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: files)),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('报告.txt'), findsOneWidget);

    await pullToRefresh(tester, find.text('报告.txt'));

    expect(find.text('失效回退文件.txt'), findsOneWidget);
    expect(find.text('文件夹读取失败'), findsNothing);

    initialGate.complete(page([file]));
    await tester.pumpAndSettle();
    expect(find.text('失效回退文件.txt'), findsOneWidget);
  });

  testWidgets('静默刷新返回新列表时裁剪已失效的选中句柄', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = _ControlledFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: files)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpAndSettle();

    final refreshGate = Completer<ReadResult<BhpanPage>>();
    files.dirGates['root'] = refreshGate;

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: files)),
        ),
      ),
    );
    await tester.pump();

    await tester.longPress(find.text('报告.txt'));
    await tester.pump();
    await tester.tap(find.text('课程资料'));
    await tester.pump();
    expect(
      tester.widget<BhpanSelectionBar>(find.byType(BhpanSelectionBar)).count,
      2,
    );

    refreshGate.complete(page([folder, _secondFolder, _freshFile]));
    await tester.pumpAndSettle();

    expect(find.text('报告.txt'), findsNothing);
    expect(find.text('更新后的报告.txt'), findsOneWidget);
    expect(
      tester.widget<BhpanSelectionBar>(find.byType(BhpanSelectionBar)).count,
      1,
    );
  });
}
