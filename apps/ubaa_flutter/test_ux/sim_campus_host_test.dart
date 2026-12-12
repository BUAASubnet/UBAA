import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import 'support/real_stack_app.dart';

/// 只替换操作系统文件选择器，文件上传、确认、页面刷新走正式业务代码。
class _FilePicker implements BhpanFilePicker {
  _FilePicker(this.file);
  final File file;
  int releases = 0;
  @override
  Future<BhpanLocalFile?> pick() async => BhpanLocalFile(
    path: file.path,
    name: 'notes.txt',
    release: () async {
      releases++;
    },
  );
}

void main() {
  testWidgets('真实 Host 打开作业，选文件后取消不写入，重新选择并确认后可见提交回执', (tester) async {
    tester.view.physicalSize = const Size(430, 1150);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final stack = (await tester.runAsync(RealStackTestEnv.create))!;
    final root = Directory('${stack.configDir.path}/school');
    stack.server.useSchool(root);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });
    final file = File('${stack.configDir.path}/notes.txt')
      ..writeAsStringSync('合成练习：整理课堂证明。');
    final picker = _FilePicker(file);
    await tester.pumpWidget(
      stack.buildHost(
        bhpanFilePicker: picker,
        openExternalLink: (_) async => false,
      ),
    );
    Future<void> tap(Finder f) async {
      await pumpUntilReal(
        tester,
        () => f.evaluate().isNotEmpty,
        reason: '应出现 $f',
        timeout: const Duration(seconds: 6),
      );
      await tester.ensureVisible(f.last);
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(f.last);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
    }

    await pumpUntilReal(
      tester,
      () => find.byType(TextField).evaluate().length >= 2,
    );
    await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tap(find.widgetWithText(FilledButton, '登录'));
    await tap(find.text('学习').hitTestable());
    await tap(find.text('作业'));
    await tap(find.textContaining('下周练习'));
    for (final confirm in [false, true]) {
      await tap(find.widgetWithText(FilledButton, '提交作业'));
      expect(find.textContaining('notes.txt'), findsOneWidget);
      expect(find.textContaining('下周练习'), findsWidgets);
      expect(stack.server.assignmentSubmitCount, 0);
      expect(Directory('${root.path}/school-blobs').existsSync(), isFalse);
      await tap(find.text(confirm ? '确认提交' : '取消'));
      await pumpUntilReal(tester, () => picker.releases == (confirm ? 2 : 1));
    }
    await pumpUntilReal(
      tester,
      () => find.textContaining('notes.txt').evaluate().isNotEmpty,
    );
    expect(stack.server.assignmentSubmitCount, 1);
    final uploaded = Directory('${root.path}/school-blobs')
        .listSync()
        .whereType<File>()
        .single;
    expect(uploaded.readAsBytesSync(), file.readAsBytesSync());
  });
}
