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
  testWidgets('聊天选择作业文件，提交回执触发后续只读查询，模型和历史均不含本机文件', (tester) async {
    final folder = Directory(Platform.environment['UBAA_TASK_DIR']!);
    File('${folder.path}/steps.json').writeAsStringSync(
      jsonEncode([
        {
          'calls': [
            {
              'name': 'propose_files',
              'arguments': {
                'operation': 'spoc_submit',
                'fields': ['name'],
                'terms': ['下周练习'],
              },
            },
          ],
        },
        {
          'receipt': {'status': 'applied'},
          'local_only': ['local-only.txt', 'LOCAL_FILE_CONTENT', folder.path],
          'calls': [
            {'name': 'query_loans', 'arguments': {}},
          ],
        },
        {
          'local_only': ['local-only.txt', 'LOCAL_FILE_CONTENT', folder.path],
          'content': '已提交作业并查好当前借阅。',
        },
      ]),
    );
    final picker = _Picker(folder);
    final d = ChatDriver(tester);
    await d.open(picker: picker);
    final school = d.stack.server;
    final before = await d.agenda();
    expect(await tester.runAsync(d.assistant.conversations), isEmpty);
    await d.ask(
      '帮我提交作业《下周练习》，确认交上去了再查借阅。',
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
          () => picker.releases == 1,
          reason: '文件未释放',
        );
        await pumpUntilReal(tester, () => d.has('仅本次') || d.has('当前借阅 · 完整'));
        if (d.has('仅本次')) await d.tap(find.text('仅本次'));
      },
    );
    expect(picker.releases, 1);
    expect(school.assignmentSubmitCount, 1);
    expect(school.roomSubmitCount, 0);
    expect(school.renewAttempts, 0);
    expect(find.text('本机办理结果'), findsOneWidget);
    expect(find.text('当前借阅 · 完整'), findsOneWidget);
    expect(find.textContaining('local-only.txt'), findsNothing);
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
    final history = (await tester.runAsync(() async {
      final chat = (await d.assistant.conversations()).single;
      return (await d.assistant.messages(chat.id)).messages;
    }))!;
    expect(history.length, 2);
    expect(
      history.any(
        (m) =>
            m.text.contains('local-only.txt') ||
            m.text.contains('LOCAL_FILE_CONTENT'),
      ),
      isFalse,
    );
    expect(await d.agenda(), before);
    final calls = File('${folder.path}/counts')
        .readAsLinesSync()
        .map((s) => jsonDecode(s) as Map);
    expect(calls.map((row) => row['tools']), [
      ['propose_files'],
      ['query_loans'],
      <String>[],
    ]);
    expect(
      calls.every((row) => row['live'] == false && row['status'] == 200),
      isTrue,
    );
  });
}
