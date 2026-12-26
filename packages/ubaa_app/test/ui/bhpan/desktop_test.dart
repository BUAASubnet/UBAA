import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_app/src/ui/common/search_field.dart';
import 'package:ubaa_app/domain.dart';
import 'support.dart';
import 'view_test.dart' show mount;

class _ErrorFiles extends Files {
  _ErrorFiles(this.kind);
  final UbaaErrorKind kind;
  bool fail = true;
  int logins = 0;
  AsyncPause? loginPause;

  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    if (fail && query.view == BhpanReadView.directory) {
      reads.add(query);
      throw UiError(
        code: UbaaErrorCode.permissionDenied,
        kind: kind,
        title: '暂时无法读取',
        message: '合成读取失败',
      );
    }
    return super.read(query);
  }

  @override
  Future<void> login() async {
    logins++;
    await loginPause?.pause();
  }
}

class _SerializedLoginFiles extends Files {
  _SerializedLoginFiles(this.loginPause);

  final AsyncPause loginPause;
  final rejected = <String>[];
  final _issued = <String>{};
  Completer<void>? _loginLock;
  int _revision = 0;
  bool expired = false;

  BhpanItem _issue(String id, String name, BhpanItemKind kind) {
    final handle = '$id-$_revision';
    _issued.add(handle);
    return BhpanItem(
      handle: handle,
      name: name,
      kind: kind,
      scope: BhpanScope.personal,
    );
  }

  @override
  Future<void> login() async {
    final lock = _loginLock = Completer<void>();
    _issued.clear();
    _revision++;
    try {
      await loginPause.pause();
      expired = false;
    } finally {
      _loginLock = null;
      lock.complete();
    }
  }

  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    reads.add(query);
    await _loginLock?.future;
    if (query.view == BhpanReadView.personalRoot) {
      return page([_issue('root', root.name, root.kind)]);
    }
    final target = query.target!;
    if (!_issued.contains(target)) {
      rejected.add(target);
      throw const UiError(
        code: UbaaErrorCode.invalidInput,
        title: '目录读取失败',
        message: '云盘目标已失效，请刷新后重新选择',
      );
    }
    if (expired) {
      throw const UiError(
        code: UbaaErrorCode.authenticationRequired,
        kind: UbaaErrorKind.authentication,
        title: '云盘登录已失效',
        message: '请重新登录',
      );
    }
    return page(switch (target) {
      _ when target == 'root-$_revision' => [
        _issue('folder', folder.name, folder.kind),
      ],
      _ when target == 'folder-$_revision' => [
        _issue('slides', '课件目录', BhpanItemKind.folder),
        if (_revision > 0) _issue('fresh', '重登后读到的报告.txt', file.kind),
      ],
      _ => [_issue('notes', '课程笔记.txt', file.kind)],
    });
  }
}

void main() {
  testWidgets('下拉刷新排在云盘重登之后时恢复当前目录和子目录句柄', (tester) async {
    final pause = AsyncPause();
    final files = _SerializedLoginFiles(pause);
    await mount(tester, files);
    await tester.tap(find.text(folder.name));
    await tester.pumpAndSettle();
    final slides = find.text('课件目录');
    files.expired = true;
    await pullToRefresh(tester, slides);

    try {
      await tester.tap(find.widgetWithText(FilledButton, '重新登录云盘'));
      await tester.pump();
      await tester.runAsync(
        () => pause.reached.timeout(const Duration(seconds: 5)),
      );
      final beforeRefresh = files.reads.length;
      await tester.fling(slides, const Offset(0, 400), 1000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(files.reads.skip(beforeRefresh).single.target, 'folder-0');
      expect(files.rejected, isEmpty);
    } finally {
      pause.release();
      await tester.pumpAndSettle();
    }

    expect(files.rejected, ['folder-0']);
    expect(find.text('重登后读到的报告.txt'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, '重试'), findsNothing);
    await tester.tap(slides);
    await tester.pumpAndSettle();
    expect(files.reads.last.target, 'slides-1');
    expect(find.text('课程笔记.txt'), findsOneWidget);
  });

  testWidgets('下拉刷新成功后迟到的云盘重连不阻止打开目录', (tester) async {
    final pause = AsyncPause();
    final files = _ErrorFiles(UbaaErrorKind.authentication)
      ..fail = false
      ..loginPause = pause;
    await mount(tester, files);
    files.fail = true;
    await pullToRefresh(tester, find.text('报告.txt'));
    await tester.tap(find.widgetWithText(FilledButton, '重新登录云盘'));
    try {
      await tester.pump();
      await tester.runAsync(
        () => pause.reached.timeout(const Duration(seconds: 5)),
      );
      files.fail = false;
      final beforeRefresh = files.reads.length;
      await pullToRefresh(tester, find.text('报告.txt'));
      expect(files.reads.skip(beforeRefresh).single.target, 'root');
      expect(find.text('课程资料'), findsOneWidget);
    } finally {
      pause.release();
      await tester.pumpAndSettle();
    }
    final beforeOpen = files.reads.length;
    await tester.tap(find.text('课程资料'));
    await tester.pumpAndSettle();
    expect(files.reads.skip(beforeOpen).map((query) => query.target), [
      'folder',
    ]);
    expect(find.text('这个文件夹是空的'), findsOneWidget);
  });

  for (final modifier in [
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.controlLeft,
  ]) {
    testWidgets('云盘快捷键聚焦搜索，Esc 依次清除多选和搜索 $modifier', (tester) async {
      final files = Files();
      await mount(tester, files);
      final reads = files.reads.length;
      Future<void> search() async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<UiSearchField>(find.byType(UiSearchField))
              .focusNode!
              .hasFocus,
          isTrue,
        );
      }

      await search();
      await tester.enterText(find.byType(TextField), '课程');
      await tester.pumpAndSettle();
      expect(find.text('报告.txt'), findsNothing);
      await tester.longPress(find.text('课程资料'));
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('已选 1 项'), findsNothing);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        '课程',
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('报告.txt'), findsOneWidget);
      await search();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(files.reads.length, reads);
    });
  }

  for (final kind in [UbaaErrorKind.authentication, UbaaErrorKind.upstream]) {
    testWidgets('云盘根据错误类别选择重新登录或重读目录 $kind', (tester) async {
      final files = _ErrorFiles(kind);
      await mount(tester, files);
      final authentication = kind == UbaaErrorKind.authentication;
      final action = find.widgetWithText(
        FilledButton,
        authentication ? '重新登录云盘' : '重试',
      );
      files.fail = false;
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(files.logins, authentication ? 1 : 0);
      expect(files.reads.last.target, 'root');
      expect(find.text('报告.txt'), findsOneWidget);
    });
  }
}
