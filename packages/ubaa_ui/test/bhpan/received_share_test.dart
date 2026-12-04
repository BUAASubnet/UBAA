import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_ui/src/features/bhpan/chrome.dart';
import 'package:ubaa_ui/src/features/bhpan/location.dart';
import 'interaction/support.dart';
import 'support.dart';

const received = BhpanItem(
  handle: 'received-file',
  name: '分享文件.txt',
  kind: BhpanItemKind.file,
  scope: BhpanScope.receivedShare,
  bytes: 120,
);

class ReceivedFiles extends Files {
  bool denied = false;
  Completer<BhpanPage>? pendingShare;
  @override
  Future<BhpanPage> read(BhpanRead query) async {
    if (query.view == BhpanReadView.receivedShare) {
      reads.add(query);
      if (denied) {
        throw const UiError(
          code: UbaaErrorCode.permissionDenied,
          title: '分享授权不可用',
          message: '分享授权不可用，请检查密码、有效期和权限',
        );
      }
      if (pendingShare case final pending?) return pending.future;
      return page([received]);
    }
    return super.read(query);
  }
}

Future<void> openReceived(
  WidgetTester tester,
  ReceivedFiles files, {
  Future<WriteOutcome?> Function(BhpanMutation, [BhpanWriteStyle])? run,
}) async {
  tester.view.physicalSize = const Size(1000, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: Scaffold(
        body: BhpanView(
          access: BhpanAccess(service: files, runWrite: run),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await enterReceived(tester, 'fixture');
  await tester.pumpAndSettle();
  expect(find.text('分享文件.txt'), findsOneWidget);
}

Future<void> enterReceived(WidgetTester tester, String share) async {
  await openPlace(tester, '打开分享链接');
  await tester.enterText(
    find.widgetWithText(TextField, '分享链接'),
    'https://bhpan.synthetic/share/$share 提取码：fixturepassword',
  );
  await tester.tap(find.widgetWithText(TextField, '提取码（没有可不填）'));
  await tester.testTextInput.receiveAction(TextInputAction.done);
}

void main() {
  testWidgets('换号后先完成新分享，迟到的旧单文件分享不污染结果和刷新', (tester) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final pending = Completer<BhpanPage>();
    final old = ReceivedFiles()..pendingShare = pending;
    final next = ReceivedFiles();
    Future<void> mount(ReceivedFiles files, String account) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: BhpanView(
              scopeKey: account,
              access: BhpanAccess(service: files),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await mount(old, 'fixture-old-account');
    try {
      await enterReceived(tester, 'old');
      await tester.pump();
      expect(old.reads.last.link, 'https://bhpan.synthetic/share/old');
      expect(find.text('分享文件.txt'), findsNothing);
      await mount(next, 'fixture-next-account');
      expect(next.reads.map((query) => query.view), [
        BhpanReadView.personalRoot,
        BhpanReadView.directory,
      ]);
      await enterReceived(tester, 'new');
      await tester.pumpAndSettle();
      expect(find.text('分享文件.txt'), findsOneWidget);
    } finally {
      pending.complete(
        page(const [
          BhpanItem(
            handle: 'fixture-old-share',
            name: '旧分享文件.txt',
            kind: BhpanItemKind.file,
            scope: BhpanScope.receivedShare,
          ),
        ]),
      );
      await tester.pumpAndSettle();
    }
    expect(find.text('旧分享文件.txt'), findsNothing);
    expect(find.text('分享文件.txt'), findsOneWidget);
    await pullToRefresh(tester, find.text('分享文件.txt'));
    expect(next.reads.last.link, 'https://bhpan.synthetic/share/new');
    expect(
      old.reads.where((query) => query.view == BhpanReadView.receivedShare),
      hasLength(1),
    );
  });

  testWidgets('单文件分享刷新保留来源，明确切库后读取个人目录', (tester) async {
    final files = ReceivedFiles();
    await openReceived(tester, files);
    final start = files.reads.length;
    await pullToRefresh(tester, find.text('分享文件.txt'));
    expect(find.text('分享文件.txt'), findsOneWidget);
    expect(find.text('报告.txt'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(BhpanLocationBar),
        matching: find.text('收到的分享'),
      ),
      findsOneWidget,
    );
    expect(files.reads.skip(start).map((q) => q.view), [
      BhpanReadView.receivedShare,
    ]);
    expect(files.reads.last.link, 'https://bhpan.synthetic/share/fixture');
    expect(files.reads.last.password, 'fixturepassword');
    final switching = files.reads.length;
    await openPlace(tester, '个人文档库');
    expect(files.reads.skip(switching).map((q) => q.view), [
      BhpanReadView.personalRoot,
      BhpanReadView.directory,
    ]);
    expect(find.text('报告.txt'), findsOneWidget);
    expect(find.text('分享文件.txt'), findsNothing);
  });

  testWidgets('单文件分享另存后回读分享，个人目录只用于选择目的地', (tester) async {
    final files = ReceivedFiles();
    final mutations = <BhpanMutation>[];
    await openReceived(
      tester,
      files,
      run: (request, [_ = const BhpanWriteStyle()]) async {
        mutations.add(request);
        return const WriteOutcome(
          operation: WriteOperation.bhpan,
          message: '已另存',
          result: WriteCommitResult(
            operation: WriteOperation.bhpan,
            success: true,
            outcomeUnknown: false,
            message: '已另存',
          ),
        );
      },
    );
    final start = files.reads.length;
    final row = find.ancestor(
      of: find.text('分享文件.txt'),
      matching: find.byType(BhpanItemTile),
    );
    await tester.tap(
      find.descendant(of: row, matching: find.byTooltip('更多操作')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存到我的网盘'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存到此处'));
    await tester.pumpAndSettle();
    expect(mutations.single.kind, BhpanMutationKind.copy);
    expect(mutations.single.target, 'received-file');
    expect(mutations.single.destination, 'root');
    expect(files.reads.skip(start).map((q) => q.view), [
      BhpanReadView.personalRoot,
      BhpanReadView.directory,
      BhpanReadView.receivedShare,
    ]);
    expect(find.text('分享文件.txt'), findsOneWidget);
    expect(find.text('报告.txt'), findsNothing);
  });

  testWidgets('分享重新授权失败明确提示并保留分享读取条件', (tester) async {
    final files = ReceivedFiles();
    await openReceived(tester, files);
    files.denied = true;
    final start = files.reads.length;
    await pullToRefresh(tester, find.text('分享文件.txt'));
    expect(find.text('分享授权不可用，请检查密码、有效期和权限'), findsOneWidget);
    expect(find.text('报告.txt'), findsNothing);
    expect(files.reads.skip(start).map((q) => q.view), [
      BhpanReadView.receivedShare,
    ]);
    expect(files.reads.last.link, 'https://bhpan.synthetic/share/fixture');
    expect(files.reads.last.password, 'fixturepassword');
    await tester.tap(find.text('重新输入链接'));
    await tester.pumpAndSettle();
    expect(
      find.ancestor(
        of: find.text('打开分享链接'),
        matching: find.byWidgetPredicate(
          (w) => w is BottomSheet || w is Dialog,
        ),
      ),
      findsOneWidget,
    );
  });
}
