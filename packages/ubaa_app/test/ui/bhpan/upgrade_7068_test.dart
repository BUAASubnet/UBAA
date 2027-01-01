import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bhpan/recycle_page.dart';
import 'package:ubaa_app/src/ui/features/bhpan/revisions_page.dart';
import 'package:ubaa_app/src/ui/features/bhpan/shares_page.dart';
import 'package:ubaa_app/ui.dart';

import 'support.dart';

class _UpgradeFiles extends Files {
  final recycleCalls = <(int, int)>[];
  final restoredPolicies = <(String, BhpanDupPolicy)>[];
  final restoredRevs = <(String, String)>[];
  final searchCalls = <(String, int, int)>[];
  final uploadedPolicies = <(String, BhpanDupPolicy)>[];

  @override
  Future<BhpanQuota> quota() async => const BhpanQuota(
    allocatedBytes: 100 * 1024 * 1024 * 1024,
    usedBytes: 12 * 1024 * 1024 * 1024,
  );

  @override
  Future<BhpanRecycleRetention> recycleRetention() async =>
      const BhpanRecycleRetention(adminControl: false, days: -1);

  @override
  Future<BhpanRecycleListPage> recycleListPage(int start, int limit) async {
    recycleCalls.add((start, limit));
    if (start == 0) {
      return const BhpanRecycleListPage(
        items: [
          BhpanItem(
            handle: 'rec-1',
            name: '旧课件.pdf',
            kind: BhpanItemKind.file,
            scope: BhpanScope.recycle,
            bytes: 2048,
          ),
        ],
        start: 0,
        limit: 100,
        hasMore: true,
      );
    }
    return const BhpanRecycleListPage(
      items: [
        BhpanItem(
          handle: 'rec-2',
          name: '第二页文件.docx',
          kind: BhpanItemKind.file,
          scope: BhpanScope.recycle,
          bytes: 4096,
        ),
      ],
      start: 1,
      limit: 100,
      hasMore: false,
    );
  }

  @override
  Future<BhpanReceipt> restoreWithPolicy(
    String item,
    BhpanDupPolicy policy,
  ) async {
    restoredPolicies.add((item, policy));
    return const BhpanReceipt();
  }

  @override
  Future<BhpanSearchResult> search(
    String keyword, {
    String? scopeFolder,
    int start = 0,
    int rows = 50,
  }) async {
    searchCalls.add((keyword, start, rows));
    if (start == 0) {
      return const BhpanSearchResult(
        hits: [
          BhpanSearchHit(
            item: BhpanItem(
              handle: 'hit-1',
              name: '实验报告.pdf',
              kind: BhpanItemKind.file,
              scope: BhpanScope.personal,
              bytes: 1024,
            ),
            parentPath: '课程资料/大三',
          ),
        ],
        totalHits: 2,
        next: 1,
      );
    }
    return const BhpanSearchResult(
      hits: [
        BhpanSearchHit(
          item: BhpanItem(
            handle: 'hit-2',
            name: '实验数据.csv',
            kind: BhpanItemKind.file,
            scope: BhpanScope.personal,
            bytes: 512,
          ),
          parentPath: '课程资料/大三/数据',
        ),
      ],
      totalHits: 2,
      next: 2,
    );
  }

  @override
  Future<List<BhpanFileRevision>> fileRevisions(String fileHandle) async => [
    const BhpanFileRevision(
      rev: 'rev-current-002',
      name: '报告.txt',
      size: 2048,
      modifiedAt: 1762333200000000,
      editor: '张三',
    ),
    const BhpanFileRevision(
      rev: 'rev-older-001',
      name: '报告.txt',
      size: 1024,
      modifiedAt: 1762246800000000,
      editor: '李四',
    ),
  ];

  @override
  Future<BhpanReceipt> restoreRevision(String item, String rev) async {
    restoredRevs.add((item, rev));
    return const BhpanReceipt();
  }

  @override
  Future<List<BhpanShare>> shares({String? item}) async => const [
    BhpanShare(
      handle: 'share-1',
      title: '期末复习资料',
      path: '学习/期末复习资料',
      expiresAt: bhpanNeverExpires,
      createdAt: '2026-11-01T08:30:00+08:00',
      passwordRequired: true,
      limitedTimes: 10,
      accessedTimes: 7,
      permissions: [BhpanPermission.display, BhpanPermission.download],
      canUpdate: true,
    ),
  ];

  @override
  Future<BhpanReceipt> uploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BhpanDupPolicy policy,
    BhpanTransferTask? transfer,
  }) async {
    uploadedPolicies.add((name, policy));
    return const BhpanReceipt();
  }
}

void main() {
  testWidgets('云盘主界面展示空间配额并支持跨目录全局搜索与加载更多', (tester) async {
    final files = _UpgradeFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(access: BhpanAccess(service: files)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('bhpan-quota-bar')), findsOneWidget);
    expect(find.textContaining('12.00 GB / 100.00 GB'), findsOneWidget);

    await tester.tap(find.byTooltip('搜索'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bhpan-search-scope-all')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '实验');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('bhpan-search-submit')));
    await tester.pumpAndSettle();

    expect(find.text('全云盘共找到 2 项'), findsOneWidget);
    expect(find.text('实验报告.pdf'), findsOneWidget);
    expect(find.textContaining('课程资料/大三'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('bhpan-search-load-more')));
    await tester.pumpAndSettle();
    expect(find.text('实验数据.csv'), findsOneWidget);
    expect(files.searchCalls, [('实验', 0, 50), ('实验', 1, 50)]);
  });

  testWidgets('上传支持显式选择同名处理策略（覆盖/自动重命名）', (tester) async {
    final files = _UpgradeFiles();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: BhpanView(
            access: BhpanAccess(
              service: files,
              pickFile: () async =>
                  const BhpanLocalFile(path: '/tmp/a.txt', name: '报告.txt'),
              runWrite: (_, [_ = const BhpanWriteStyle()]) async => null,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('bhpan-create')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bhpan-create-upload-policy')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bhpan-policy-rename')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 4));

    expect(files.uploadedPolicies, [('报告.txt', BhpanDupPolicy.rename)]);
  });

  testWidgets('回收站支持保留期展示、分页加载更多与自动重命名还原', (tester) async {
    final files = _UpgradeFiles();
    final scope = ValueNotifier(0);
    addTearDown(scope.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: BhpanRecyclePage(
          service: files,
          runWrite: (_, [_ = const BhpanWriteStyle()]) async => null,
          scope: scope,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('永久保留，手动清空前持续占用空间'), findsOneWidget);
    expect(find.text('旧课件.pdf'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('bhpan-recycle-load-more')));
    await tester.pumpAndSettle();
    expect(find.text('第二页文件.docx'), findsOneWidget);
    expect(files.recycleCalls, [(0, 100), (1, 100)]);

    await tester.tap(find.text('旧课件.pdf'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('bhpan-action-restoreRename')));
    await tester.pumpAndSettle();
    expect(files.restoredPolicies, [('rec-1', BhpanDupPolicy.rename)]);
  });

  testWidgets('文件历史版本页支持查看与确认回滚', (tester) async {
    final files = _UpgradeFiles();
    final scope = ValueNotifier(0);
    addTearDown(scope.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: BhpanRevisionsPage(service: files, item: file, scope: scope),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('张三'), findsOneWidget);
    expect(find.textContaining('李四'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('bhpan-revision-restore-rev-older-001')),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('bhpan-revision-restore-confirm')),
    );
    await tester.pumpAndSettle();

    expect(files.restoredRevs, [('file', 'rev-older-001')]);
  });

  testWidgets('分享管理页展示原文件路径、访问次数与创建时间', (tester) async {
    final files = _UpgradeFiles();
    final scope = ValueNotifier(0);
    addTearDown(scope.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: BhpanSharesPage(
          service: files,
          runWrite: (_, [_ = const BhpanWriteStyle()]) async => null,
          scope: scope,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('期末复习资料'), findsOneWidget);
    expect(find.textContaining('学习/期末复习资料'), findsOneWidget);
    expect(find.textContaining('访问 7 次'), findsOneWidget);
    expect(find.textContaining('创建于'), findsOneWidget);
  });
}
