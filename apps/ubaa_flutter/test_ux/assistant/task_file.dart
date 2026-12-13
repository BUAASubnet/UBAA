import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/real_stack_app.dart';
import 'driver.dart';

final class _Picker implements BhpanFilePicker {
  _Picker(this.folder);
  final Directory folder;
  int picks = 0, releases = 0;
  @override
  Future<BhpanLocalFile?> pick() async {
    picks++;
    final file = File('${folder.path}/local-only.txt')
      ..writeAsStringSync('LOCAL_FILE_CONTENT');
    return BhpanLocalFile(
      path: file.path,
      name: 'local-only.txt',
      release: () async {
        releases++;
      },
    );
  }
}

void main() {
  testWidgets('单笔办理经真实 FRB 交给本机选文件，确认后只提交一次', (tester) async {
    final folder = Directory(Platform.environment['UBAA_TASK_DIR']!);
    final picker = _Picker(folder);
    final d = ChatDriver(tester);
    await d.open(picker: picker);
    final school = d.stack.server;
    final before = await d.agenda();
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    await d.ask(
      '帮我提交作业《下周练习》。',
      standalone: true,
      afterSend: () async {
        await pumpUntilReal(
          tester,
          () => d.has('确认提交这份作业？') || d.has('选择要提交的作业'),
          reason: '正式助手没有打开本机文件交接',
        );
        if (d.has('选择要提交的作业')) {
          await d.tap(find.widgetWithText(ListTile, '下周练习'));
        }
        await d.wait(find.text('确认提交这份作业？'));
        expect(find.textContaining('local-only.txt'), findsOneWidget);
        expect(find.textContaining('下周练习'), findsWidgets);
        expect(picker.picks, 1);
        expect(school.assignmentSubmitCount, 0);
        await d.tap(find.text('确认提交'));
        await pumpUntilReal(
          tester,
          () =>
              picker.releases == 1 &&
              find.byType(SelectableText).evaluate().isNotEmpty,
          reason: '单笔文件交接应释放所选文件并自动回到助手显示回执',
        );
      },
    );
    expect(picker.releases, 1);
    expect(school.assignmentSubmitCount, 1);
    expect(school.roomSubmitCount, 0);
    expect(school.renewAttempts, 0);
    final receipt = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((text) => text.data ?? '')
        .singleWhere((text) => text.startsWith('本机办理结果：'));
    expect(receipt.contains('已提交 SPOC 文件作业。'), isTrue);
    expect(receipt.contains('local-only.txt'), isFalse);
    final files = tester
        .widget<AssistantEntry>(
          find.byType(AssistantEntry, skipOffstage: false),
        )
        .files!;
    final read = (await tester.runAsync(() => files.readAssignments!('a3')))!;
    final data = read.details.single.presentation as SpocAssignmentPresentation;
    expect(data.status, AssignmentSubmissionStatus.submitted);
    expect(data.submittedFile?.fileName, 'local-only.txt');
    final blob = Directory('${d.stack.configDir.path}/school/school-blobs')
        .listSync()
        .whereType<File>()
        .single;
    expect(blob.readAsStringSync() == 'LOCAL_FILE_CONTENT', isTrue);
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    expect(await d.agenda(), before);
    final calls = File('${folder.path}/counts')
        .readAsLinesSync()
        .map((s) => jsonDecode(s) as Map);
    expect(calls.map((row) => row['tools']), [
      ['school_action'],
      ['submit'],
    ]);
    expect(
      calls.every((row) => row['live'] == false && row['status'] == 200),
      isTrue,
    );
  });
}
