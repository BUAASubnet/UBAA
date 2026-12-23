import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';

import 'harness.dart';

final class _FakeTransferTask implements BhpanTransferTask {
  bool cancelled = false;
  bool disposed = false;

  @override
  void cancel() => cancelled = true;

  @override
  void dispose() => disposed = true;

  @override
  Future<BhpanTransferProgress> progress() async => const BhpanTransferProgress(
    phase: BhpanTransferPhase.downloading,
    bytes: 512,
    total: 1024,
  );
}

final class _FakeDestination implements BhpanDownloadDestination {
  _FakeDestination(this.path);

  @override
  final String path;
  bool delivered = false;
  bool discarded = false;

  @override
  bool get overwrite => true;

  @override
  Future<void> deliver(bool Function() isCurrent) async {
    delivered = true;
  }

  @override
  Future<void> discard() async {
    discarded = true;
  }
}

void main() {
  testWidgets('合并加号菜单支持选文件，且非视觉模型仍可发送文档并在新会话释放句柄', (tester) async {
    final service = ChatTestService()
      ..items = const [
        AiModelProfile(
          consentConfirmed: true,
          id: 'text-only',
          name: '纯文本模型',
          baseUrl: 'https://text.example.org',
          model: 'text-m',
          probe: (
            vision: AiSupport.unsupported,
            reasoning: AiSupport.unknown,
            streaming: AiSupport.supported,
            tools: AiSupport.supported,
            nonStreaming: false,
          ),
        ),
      ];
    var released = false;
    final sample = BhpanLocalFile(
      path: '/tmp/lab2.pdf',
      name: '实验二.pdf',
      release: () async => released = true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AiChatPage(
          service: service,
          pickImage: () async => AiImageAttachment(
            bytes: Uint8List.fromList([137, 80, 78, 71]),
            width: 1,
            height: 1,
          ),
          pickFile: () async => sample,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 加号按钮位于输入框右侧，且不展示联网搜索开关
    expect(find.byKey(const ValueKey('ai-web-search-toggle')), findsNothing);
    final inputBox = tester.getRect(find.byType(TextField));
    final attachBox = tester.getRect(
      find.byKey(const ValueKey('ai-attach-menu')),
    );
    expect(attachBox.left, greaterThanOrEqualTo(inputBox.right - 1));

    // 点击加号展开内嵌附件栏时不抢夺输入框焦点（不强制收起键盘）
    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);

    await tester.tap(find.byTooltip('添加图片或文件'));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.text('添加文件'));
    await tester.pumpAndSettle();

    expect(find.text('实验二.pdf'), findsOneWidget);
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();

    expect(service.lastFiles.map((f) => f.name), ['实验二.pdf']);
    expect(service.created, ['文件对话']);
    expect(released, isFalse);

    await replyToChat(tester, service, '已读取实验二.pdf');
    await pressChatButton(tester, '新会话');
    expect(released, isTrue);
  });

  testWidgets('非阻塞下载卡片支持单文件保存/预览及云盘多选打包保存', (tester) async {
    final service = ChatTestService();
    final savedPaths = <String>[];
    final previewedPaths = <String>[];
    final zipCalls = <(List<String>, String)>[];

    await tester.pumpWidget(
      MaterialApp(
        home: AiChatPage(
          service: service,
          pickDownload: (name, _) async => _FakeDestination('/save/$name'),
          previewFile: (name, _) async => _FakeDestination('/preview/$name'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await askChat(tester, '把课件发给我下载');
    service.lastTools!.onTask(
      AiFileDeliveryCard(
        items: const [
          AiFileDeliveryItem(
            deliveryId: 'd1',
            name: '第一章.pdf',
            sourceLabel: 'SPOC 课件',
            sizeBytes: 2048,
          ),
        ],
        createTransfer: _FakeTransferTask.new,
        download: (id, dest, {required overwrite, required transfer}) async {
          if (dest.startsWith('/preview/')) {
            previewedPaths.add('$id:$dest');
          } else {
            savedPaths.add('$id:$dest');
          }
          return (bytes: 2048, batch: false);
        },
        downloadBhpanZip:
            (
              ids,
              zipName,
              dest, {
              required overwrite,
              required transfer,
            }) async {
              zipCalls.add((ids, zipName));
              return (bytes: 4096, batch: true);
            },
      ),
    );
    await replyToChat(tester, service, '点击下方卡片即可保存或预览。');

    expect(find.text('第一章.pdf'), findsOneWidget);
    await tester.tap(find.text('保存文件'));
    await tester.pumpAndSettle();
    expect(savedPaths, ['d1:/save/第一章.pdf']);

    await tester.tap(find.text('预览'));
    await tester.pumpAndSettle();
    expect(previewedPaths, ['d1:/preview/第一章.pdf']);

    // 第二轮展示多选云盘文件打包保存
    await askChat(tester, '把云盘两份讲义一起下载');
    service.lastTools!.onTask(
      AiFileDeliveryCard(
        items: const [
          AiFileDeliveryItem(
            deliveryId: 'b1',
            name: '讲义1.pptx',
            sourceLabel: '北航云盘',
            sizeBytes: 1024,
            canBatchZip: true,
          ),
          AiFileDeliveryItem(
            deliveryId: 'b2',
            name: '讲义2.pptx',
            sourceLabel: '北航云盘',
            sizeBytes: 2048,
            canBatchZip: true,
          ),
        ],
        createTransfer: _FakeTransferTask.new,
        download: (id, dest, {required overwrite, required transfer}) async =>
            (bytes: 1024, batch: false),
        downloadBhpanZip:
            (
              ids,
              zipName,
              dest, {
              required overwrite,
              required transfer,
            }) async {
              zipCalls.add((ids, zipName));
              return (bytes: 3072, batch: true);
            },
      ),
    );
    await replyToChat(tester, service, '已列出云盘讲义。');

    await tester.tap(find.text('打包保存所选（2）'));
    await tester.pumpAndSettle();
    expect(zipCalls, hasLength(1));
    expect(zipCalls.single.$1, ['b1', 'b2']);
    expect(zipCalls.single.$2, '云盘下载.zip');
  });

  testWidgets('SPOC 作业确认卡原地选文件、校验扩展名并回传路径给后端', (tester) async {
    final service = ChatTestService();
    final queue = <BhpanLocalFile>[
      BhpanLocalFile(path: '/tmp/bad.zip', name: 'bad.zip'),
      BhpanLocalFile(path: '/tmp/report.pdf', name: 'report.pdf'),
    ];
    AiApprovalDecision? received;

    await tester.pumpWidget(
      MaterialApp(
        home: AiChatPage(
          service: service,
          pickFile: () async => queue.removeAt(0),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await askChat(tester, '帮我交操作系统实验二');
    service.lastTools!.onTask(
      AiTaskApproval.structured(
        operation: '提交 SPOC 作业',
        accept: '确认提交',
        reject: '取消',
        items: const [
          AiApprovalItem(
            target: '操作系统 · 实验二',
            consequence: '提交确认时选择的本地文件',
            tool: 'files_submit_assignment',
            fileWrite: AiFileWriteProposal(
              kind: AiFileWriteKind.submitSpoc,
              needsLocalFile: true,
              destinationLabel: '操作系统 · 实验二',
              deadline: '2026-12-30 23:59',
              allowedExtensions: ['.pdf'],
              existingSubmission: 'old_report.pdf',
            ),
          ),
        ],
        respondDecision: (decision) => received = decision,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('将覆盖已有提交：old_report.pdf'), findsOneWidget);
    // 未选文件前确认按钮禁用
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text('确认提交'),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed,
      isNull,
    );

    // 选入不合法格式 .zip
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();
    expect(find.textContaining('文件格式不符'), findsOneWidget);
    expect(
      tester
          .widget<ButtonStyleButton>(
            find.ancestor(
              of: find.text('确认提交'),
              matching: find.bySubtype<ButtonStyleButton>(),
            ),
          )
          .onPressed,
      isNull,
    );

    // 更换为合法 .pdf 后启用并提交
    await tester.tap(find.text('更换'));
    await tester.pumpAndSettle();
    expect(find.text('report.pdf'), findsOneWidget);
    await tester.tap(find.text('确认提交'));
    await tester.pump();

    expect(received?.approved, isTrue);
    expect(received?.edits.single.localFilePath, '/tmp/report.pdf');
    expect(received?.edits.single.localFileName, 'report.pdf');
  });

  testWidgets('图书馆云打印确认卡展示打印标签并支持原地选本地文件提交', (tester) async {
    final service = ChatTestService();
    AiApprovalDecision? received;

    await tester.pumpWidget(
      MaterialApp(
        home: AiChatPage(
          service: service,
          pickFile: () async =>
              BhpanLocalFile(path: '/tmp/notes.pdf', name: 'notes.pdf'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await askChat(tester, '帮我打印这份讲义');
    service.lastTools!.onTask(
      AiTaskApproval.structured(
        operation: '提交图书馆云打印',
        accept: '确认打印',
        reject: '取消',
        items: const [
          AiApprovalItem(
            target: '图书馆云打印',
            consequence: '将「确认时选择的本地文件」提交图书馆云打印（黑白 · A4 · 双面长边 · 1 份）',
            tool: 'files_manage_print',
            fileWrite: AiFileWriteProposal(
              kind: AiFileWriteKind.cloudPrint,
              needsLocalFile: true,
              destinationLabel: '图书馆云打印',
            ),
          ),
        ],
        respondDecision: (decision) => received = decision,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('图书馆云打印'), findsOneWidget);
    await tester.tap(find.text('选择文件'));
    await tester.pumpAndSettle();
    expect(find.text('notes.pdf'), findsOneWidget);

    await tester.tap(find.text('确认打印'));
    await tester.pump();

    expect(received?.approved, isTrue);
    expect(received?.edits.single.localFilePath, '/tmp/notes.pdf');
    expect(received?.edits.single.localFileName, 'notes.pdf');
  });
}
