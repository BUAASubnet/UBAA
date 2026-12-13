import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/navigation/shell_inputs.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/files.dart';
import 'package:ubaa_ui/src/features/cloud_print/access.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_access.dart';
import 'package:ubaa_ui/src/features/coursework/spoc_files_access.dart';
import 'package:ubaa_ui/src/theme.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';

import '../../bhpan/support.dart' as pan;
import '../spoc_classroom/fixture.dart' show ClassroomFixture;
import 'chat/harness.dart' show pressChatButton;

part 'files_platform_cases.dart';
part 'files_batch_cases.dart';
part 'files_business_cases.dart';

class _Assistant implements AiService {
  @override
  bool sensitiveInput(String text) => text.contains('演示凭据值');
  bool full = false;
  bool campus = false;
  @override
  Future<List<AiModelProfile>> profiles() async => [
    AiModelProfile(
      id: 'a',
      name: '测试',
      baseUrl: 'https://example.org',
      model: 'a',
      fullAccess: full,
      campusAccess: campus,
    ),
  ];
  @override
  void resetTemporary() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('文件操作不应调用对话或历史：${invocation.memberName}');
}

Future<void> _open(
  WidgetTester tester,
  AiFileAccess access, {
  _Assistant? service,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiChatPage(
        service: service ?? _Assistant(),
        files: access,
        initialDraft: '请提交另一个文件',
      ),
    ),
  );
  await tester.pumpAndSettle();
  await pressChatButton(tester, '文件办理');
}

Future<void> _tap(WidgetTester tester, String text) async {
  final target = find.text(text).last;
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

class _Files implements SpocFilesService {
  @override
  Future<SpocRead<List<SpocCourse>>> courses() async => (
    route: ConnectionMode.direct,
    data: const [SpocCourse(courseId: 'c', name: '课程')],
  );
  @override
  Future<SpocRead<List<SpocCourseFile>>> courseFiles(
    String courseId, {
    String? folderId,
  }) async {
    expect(courseId, 'c');
    return (
      route: ConnectionMode.direct,
      data: [
        if (folderId == null)
          const SpocCourseFile(
            id: 'd',
            name: '目录',
            isFolder: true,
            downloadAllowed: false,
          )
        else if (folderId == 'd')
          const SpocCourseFile(
            id: 'f',
            name: '讲义',
            isFolder: false,
            downloadAllowed: true,
          ),
        const SpocCourseFile(
          id: 'x',
          name: '不可下载',
          isFolder: false,
          downloadAllowed: false,
        ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => fail('只能使用宿主保存回调');
}

class _Drive implements BhpanService {
  @override
  Future<BhpanCapabilities> capabilities() async => const BhpanCapabilities(
    directMetadata: BhpanCapability.available,
    webvpn: BhpanCapability.unavailable,
    objectTransfer: BhpanCapability.available,
    conditionalReplace: BhpanCapability.unavailable,
    limitations: [],
  );
  @override
  Future<void> login() async {}
  @override
  Future<BhpanPage> read(BhpanRead query) async => BhpanPage(
    items: const [
      BhpanItem(
        handle: 'trash',
        name: '旧文档',
        kind: BhpanItemKind.file,
        scope: BhpanScope.recycle,
      ),
    ],
    range: BhpanListRange.unknown,
    route: ConnectionMode.direct,
    fetchedAt: DateTime(2026),
  );
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('意外调用 ${invocation.memberName}');
}

class _Printer implements CloudPrintService {
  int calls = 0;
  @override
  bool isCurrent = true;
  @override
  Future<List<UiError?>> upload(
    List<PrintSource> sources,
    PrintOptions options,
  ) async {
    calls++;
    expect(sources.single.path, 'fixture');
    expect(options.copies, 1);
    return const [
      UiError(code: UbaaErrorCode.outcomeUnknown, title: '未知', message: '未知'),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('意外调用 ${invocation.memberName}');
}

FeatureResult _assignment(String? id, {int count = 0}) => FeatureResult.success(
  resolvedRoute: ConnectionMode.direct,
  details: [
    FeatureDetail(
      title: '实验一',
      presentation: SpocAssignmentPresentation(
        courseId: 'c',
        courseName: '课程',
        assignmentId: 'a',
        status: AssignmentSubmissionStatus.unsubmitted,
        statusText: '未提交',
        isDetail: id != null,
        submissionCount: count,
      ),
      actions: [
        if (id == 'a')
          const SpocSubmitAction(
            assignmentId: 'a',
            courseId: 'c',
            allowedExtensions: ['pdf'],
          ),
      ],
    ),
  ],
);

void main() {
  _batchTests();
  for (final width in [320.0, 360.0, 1100.0]) {
    testWidgets('助手工具栏宽度 $width：办理入口可见，半屏与全屏保留输入空间', (tester) async {
      tester.view.physicalSize = Size(width, 680);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: AiChatPage(
            service: _Assistant(),
            files: AiFileAccess(isCurrent: () => true),
            allowHalfScreen: width < 600,
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final full in [width >= 600, if (width < 600) true]) {
        if (full && width < 600) {
          await tester.tap(find.byTooltip('展开全屏'));
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
        expect(
          tester.getSize(find.byType(TextField)).width,
          greaterThanOrEqualTo(134),
        );
        await pressChatButton(tester, '更多操作');
        expect(find.text('单笔办理').hitTestable(), findsOneWidget);
        expect(find.text('文件办理').hitTestable(), findsOneWidget);
        expect(find.text('校园资料与导航'), findsOneWidget);
        await _tap(tester, '文件办理');
        expect(find.byType(AiFilesPage), findsOneWidget);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await pressChatButton(tester, '单笔办理');
        expect(find.text('单笔办理 · 只发送本条消息'), findsOneWidget);
        await tester.enterText(find.byType(TextField), '第一行\n第二行\n第三行\n第四行');
        if (width < 600) {
          tester.view.viewInsets = const FakeViewPadding(bottom: 345);
        }
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byTooltip('发送').hitTestable(), findsOneWidget);
        await pressChatButton(tester, '退出单笔办理');
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
      }
    });
  }
  _platformCases();
  _businessCases();
  testWidgets('文件菜单只列设备可用的分组，可直接展开目标操作', (tester) async {
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          bhpanService: _Drive(),
          cloudPrintService: CloudPrintAccess(service: _Scanner()),
        ),
      ),
    );
    expect(find.text('云打印与扫描'), findsOneWidget);
    expect(find.text('课程与课堂'), findsNothing);
    expect(find.text('作业'), findsNothing);
    expect(find.text('删除扫描件'), findsNothing);
    await _tap(tester, '云打印与扫描');
    expect(find.text('删除扫描件'), findsOneWidget);
    expect(find.text('云盘与分享'), findsOneWidget);
  });
  testWidgets('只下载用户选中的可下载课件，回执来自宿主，保留草稿', (tester) async {
    final saved = <String>[];
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        assignments: AssignmentDetailAccess(
          files: SpocFilesAccess(
            service: _Files(),
            downloadCourseFile: (file, current) async {
              expect(current(), isTrue);
              saved.add(file.id);
              return const SpocDownloadReceipt('实际名称.pdf', 42);
            },
          ),
        ),
      ),
    );
    expect(saved, isEmpty);
    await _tap(tester, '下载课件');
    await _tap(tester, '课程');
    await _tap(tester, '目录');
    expect(find.text('不可下载'), findsNothing);
    await _tap(tester, '讲义');
    expect(saved, ['f']);
    expect(find.textContaining('实际名称.pdf'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('请提交另一个文件'), findsOneWidget);
  });
  for (final changed in [false, true]) {
    testWidgets('逐条确认作业并在确认后复读，提交次数变化=$changed', (tester) async {
      var count = 0, sent = 0, released = 0;
      await _open(
        tester,
        AiFileAccess(
          isCurrent: () => true,
          readAssignments: (id) async => _assignment(id, count: count),
          assignments: AssignmentDetailAccess(
            pickFile: () async => SpocSubmitFile(
              path: 'fixture',
              name: '报告.pdf',
              release: () async {
                released++;
              },
            ),
            submit: (action, path, name) async {
              sent++;
              expect(
                (action.assignmentId, path, name),
                ('a', 'fixture', '报告.pdf'),
              );
              return const ActionResult(
                operation: WriteOperation.spocSubmitAssignment,
                success: true,
                message: '',
                spocReceipt: SpocSubmitReceipt(
                  fileId: '1',
                  fileName: '已接收.pdf',
                ),
              );
            },
          ),
        ),
      );
      await _tap(tester, '提交 SPOC 文件作业');
      await _tap(tester, '实验一');
      expect(sent, 0);
      if (changed) count++;
      await _tap(tester, '确认提交');
      expect(sent, changed ? 0 : 1);
      expect(released, 1);
      expect(find.textContaining(changed ? '已变化' : '已接收.pdf'), findsOneWidget);
    });
  }
  for (final campusOnly in [true, false]) {
    testWidgets('手动入口删除仍确认，并提示全权委托的区别，权限变化不执行：仅校园许可变化=$campusOnly', (
      tester,
    ) async {
      final service = _Assistant()
        ..full = true
        ..campus = true;
      var sent = 0;
      await _open(
        tester,
        AiFileAccess(
          isCurrent: () => true,
          files: ShellFileInputs(bhpanService: _Drive()),
          write: (request) async {
            sent++;
            return const ActionResult(
              operation: WriteOperation.bhpan,
              success: true,
              message: '',
            );
          },
        ),
        service: service,
      );
      expect(find.textContaining('明确委托'), findsOneWidget);
      expect(find.textContaining('永久删除和批量操作仍需确认'), findsOneWidget);
      await _tap(tester, '永久删除云盘文件');
      await _tap(tester, '旧文档');
      expect(sent, 0);
      if (campusOnly) {
        service.campus = false;
      } else {
        service.full = false;
      }
      await _tap(tester, '永久删除');
      expect(sent, 0);
      expect(find.textContaining('已变化'), findsOneWidget);
    });
  }
  testWidgets('打印上传结果未知不重发，释放系统选择的文件', (tester) async {
    final printer = _Printer();
    var released = 0;
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => true,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(
            service: printer,
            pickFiles: () async => [
              PrintSource(
                path: 'fixture',
                name: '文档.pdf',
                release: () async {
                  released++;
                },
              ),
            ],
          ),
        ),
      ),
    );
    await _tap(tester, '上传到待打印');
    expect(printer.calls, 0);
    await _tap(tester, '确认上传');
    await tester.pump(const Duration(seconds: 30));
    expect(printer.calls, 1);
    expect(released, 1);
    expect(find.textContaining('结果未知'), findsOneWidget);
  });
  testWidgets('系统选择期间账号失效只释放本地材料', (tester) async {
    final printer = _Printer();
    var released = 0;
    final choice = Completer<List<PrintSource>>();
    await _open(
      tester,
      AiFileAccess(
        isCurrent: () => printer.isCurrent,
        files: ShellFileInputs(
          cloudPrintService: CloudPrintAccess(
            service: printer,
            pickFiles: () => choice.future,
          ),
        ),
      ),
    );
    await tester.tap(find.text('上传到待打印'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    printer.isCurrent = false;
    choice.complete([
      PrintSource(
        path: 'fixture',
        name: '秘密.pdf',
        release: () async {
          released++;
        },
      ),
    ]);
    await tester.pumpAndSettle();
    expect(released, 1);
    expect(printer.calls, 0);
    expect(find.text('秘密.pdf'), findsNothing);
  });
}
