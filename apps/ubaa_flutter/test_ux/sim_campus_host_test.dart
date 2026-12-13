import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'support/real_stack_app.dart';
import 'support/sim_campus_server.dart' show SimCampusServer, SimFault;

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

enum _Submission { normal, lostReceipt, lostReadback }

void main() {
  for (final (scenario, name) in [
    (_Submission.normal, '选文件后取消不写入，重新确认后可见回执'),
    (_Submission.lostReceipt, '回执丢失后只读核对，不重复提交'),
    (_Submission.lostReadback, '回执和首次核对均丢失时提示结果未确认，再从详情只读核实'),
  ]) {
    testWidgets(
      'SPOC 作业：$name，详情、学习和首页待办一致',
      (tester) => _submit(tester, scenario),
    );
  }
}

const _submitPath = '/submitKcz2';

Future<void> _checkLostReceipt(
  WidgetTester tester,
  SimCampusServer server,
  _FilePicker picker,
  _Submission scenario,
  bool Function() pending,
) async {
  // 提交前也会读取同一份详情。等最终 POST 到达才拦住核对请求。
  const readback = '/queryXsSubmitKczyInfo?kczyid=a3';
  await pumpUntilReal(tester, () => server.hasPendingRequest(_submitPath));
  server.holdPath(readback);
  server.releasePath(_submitPath);
  await pumpUntilReal(
    tester,
    () => server.hasPendingRequest(readback),
    reason: '回执丢失后应只读核实原作业',
  );
  expect(server.assignmentSubmitCount, 1);
  expect(picker.releases, 1);
  final checking = find.text('正在提交…');
  expect(checking, findsOneWidget);
  await tester.tap(checking);
  await tester.pump();
  expect(find.text('确认提交'), findsNothing);
  expect(find.text('我的提交'), findsNothing);
  expect(pending(), isTrue);
  if (scenario == _Submission.lostReadback) {
    // 仅让已经到达的第一次核对断网，后续详情和列表刷新等待恢复。
    const next = '/spocnewht/';
    server.holdPath(next);
    server.fault = SimFault.offline;
    server.releasePath(readback);
    await pumpUntilReal(
      tester,
      () =>
          server.hasPendingRequest(next) &&
          find.textContaining('结果未确认').evaluate().isNotEmpty,
      reason: '没有回执和可用核对结果时必须提示结果未确认',
    );
    expect(find.text('提交成功'), findsNothing);
    expect(server.assignmentSubmitCount, 1);
    server.fault = SimFault.none;
    server.releasePath(next);
  } else {
    server.releasePath(readback);
  }
}

Future<void> _submit(WidgetTester tester, _Submission scenario) async {
  tester.view.physicalSize = const Size(430, 1150);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final stack = (await tester.runAsync(RealStackTestEnv.create))!;
  final root = Directory('${stack.configDir.path}/school');
  final server = stack.server;
  server.useSchool(root);
  addTearDown(() async {
    server.releaseAll();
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
  HomeState home() => tester
      .widget<UbaaMainShell>(find.byType(UbaaMainShell))
      .home
      .homeStateListenable!
      .value;
  bool pending() => home().todos.any(
    (todo) => todo.feature == FeatureId.spoc && todo.title == '下周练习',
  );
  await pumpUntilReal(
    tester,
    () => find.byType(UbaaMainShell).evaluate().isNotEmpty && pending(),
    reason: '提交前首页应有下周练习，不能用未加载的空列表证明提交后待办消失',
  );
  final todo = find.descendant(
    of: find.byKey(const ValueKey('home-todos')),
    matching: find.text('下周练习'),
  );
  if (todo.evaluate().isEmpty) {
    await tap(find.byKey(const ValueKey('home-todos-toggle')));
  }
  await tester.ensureVisible(todo);
  await tester.pump(const Duration(milliseconds: 250));
  expect(todo.hitTestable(), findsOneWidget);
  await tap(find.text('学习').hitTestable());
  await tap(find.text('作业'));
  await tap(find.textContaining('下周练习'));
  for (final confirm in [false, true]) {
    await tap(find.widgetWithText(FilledButton, '提交作业'));
    expect(find.textContaining('notes.txt'), findsOneWidget);
    expect(find.textContaining('下周练习'), findsWidgets);
    expect(server.assignmentSubmitCount, 0);
    expect(Directory('${root.path}/school-blobs').existsSync(), isFalse);
    final loseReceipt = confirm && scenario != _Submission.normal;
    if (loseReceipt) {
      server.fault = SimFault.unknown;
      server.holdPath(_submitPath);
    }
    await tap(find.text(confirm ? '确认提交' : '取消'));
    if (loseReceipt) {
      await _checkLostReceipt(tester, server, picker, scenario, pending);
    }
    await pumpUntilReal(tester, () => picker.releases == (confirm ? 2 : 1));
  }
  await pumpUntilReal(
    tester,
    () =>
        find.text('我的提交').evaluate().isNotEmpty &&
        find.text('notes.txt').evaluate().isNotEmpty,
    reason: '详情应显示回读到的本人文件，不能只匹配提交提示',
  );
  expect(server.assignmentSubmitCount, 1);
  final uploaded = Directory('${root.path}/school-blobs')
      .listSync()
      .whereType<File>()
      .single;
  expect(uploaded.readAsBytesSync(), file.readAsBytesSync());
  expect(find.text('已提交'), findsWidgets);
  // 在离开详情前核实首页投影，避免切页时重新加载掩盖同步遗漏。
  await pumpUntilReal(
    tester,
    () =>
        home().projected &&
        !pending() &&
        home().sources[FeatureId.spoc]!.details
            .map((row) => row.presentation)
            .whereType<SpocAssignmentPresentation>()
            .any(
              (work) =>
                  work.assignmentId == 'a3' &&
                  work.status == AssignmentSubmissionStatus.submitted,
            ),
    reason: '提交后首页来源应变为已提交，待办中移除该作业',
  );
  await tap(find.byTooltip('返回'));
  final list = find.byKey(const ValueKey('course-hub-all-assignments'));
  final row = find.descendant(of: list, matching: find.text('下周练习'));
  await pumpUntilReal(
    tester,
    () => list.evaluate().isNotEmpty && row.evaluate().isEmpty,
    reason: '作业不应留在待交列表',
  );
  await tap(find.textContaining('已提交与其他'));
  expect(row, findsOneWidget);
  await tap(find.byTooltip('返回'));
  await tap(find.byKey(const ValueKey('tab-首页')));
  expect(find.byKey(const ValueKey('home-scroll')), findsOneWidget);
  expect(todo, findsNothing);
  expect(pending(), isFalse);
  expect(server.assignmentSubmitCount, 1);
}
