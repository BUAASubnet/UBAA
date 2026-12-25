import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/navigation/shell_utility.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';
import 'package:ubaa_app/src/ui/features/assistant/assistant_shell.dart';

import 'harness.dart';

class _SwitchingService extends ChatTestService {
  final selecting = Completer<void>();

  @override
  Future<void> select(String id) async {
    await selecting.future;
    await super.select(id);
  }
}

Future<void> _open(
  WidgetTester tester,
  ChatTestService service, {
  AssistantShell? device,
  VoidCallback? open,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AssistantEntry(
        service: service,
        device: () =>
            device ??
            (open == null
                ? null
                : AssistantShell(current: () => true, feature: (_) => open())),
        child: Scaffold(
          body: Builder(
            builder: (context) =>
                AssistantEntry.headerButton(context) ?? const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await pressChatButton(tester, '打开 UBAA 助手');
}

void main() {
  test('助手宿舍查询入口随宿舍读取能力开放', () {
    ShellUtility? opened;
    final shell = AssistantShell(
      current: () => true,
      utility: (value) => opened = value,
      hasDormitory: true,
    );
    expect(shell.links, contains('dormitory'));
    shell.links['dormitory']!.open();
    expect(opened, ShellUtility.dormitory);
  });

  testWidgets('通过模型服务切换模型时保留待发草稿，对话框不展示模型或供应商名称', (tester) async {
    final service = _SwitchingService();
    await _open(tester, service);
    expect(find.text('model-a'), findsNothing);
    expect(find.textContaining('常用服务'), findsNothing);
    await tester.enterText(chatInput, '保留这条草稿');
    await pressChatButton(tester, '更多操作');
    await tapChatText(tester, '模型服务');
    await tester.tap(find.text('备用服务'));
    await tester.pump();
    service.selecting.complete();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('保留这条草稿'), findsOneWidget);
    expect(find.text('model-b'), findsNothing);
    expect(find.textContaining('备用服务'), findsNothing);
    expect(service.prompts, isEmpty);
    await pressChatButton(tester, '发送');
    expect(service.prompts, ['保留这条草稿']);
    expect(service.recipients, [secondaryProfile.id]);
    await replyToChat(tester, service, '已收到');
  });

  testWidgets('组合暂不支持时用户可自行选原业务页，不用模型或错误文字猜目标', (tester) async {
    final service = ChatTestService()
      ..sendError = const AiException('无法处理这项组合');
    var opened = 0;
    await _open(tester, service, open: () => opened++);
    await askChat(tester, '核对考试和选课');
    await tester.pumpAndSettle();
    await tapChatText(tester, '去原页办理');
    await tapChatText(tester, FeatureId.bykc.title);
    expect(opened, 1);
    expect(service.prompts, hasLength(1));
    expect(find.byType(AiChatPage), findsNothing);
  });

  testWidgets('预约结果未知跳转宿主原业务页，不另发聊天和订单', (tester) async {
    final service = ChatTestService();
    final opened = <FeatureId>[];
    await _open(
      tester,
      service,
      device: AssistantShell(current: () => true, feature: opened.add),
    );
    await askChat(tester, '预约研讨室');
    final emit = service.lastTools!.onTask;
    emit(
      AiLedgerReceipt(
        1,
        'spaces_book_or_cancel',
        '研讨室',
        AiLedgerState.uncertain,
        null,
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.unknown));
    await service.output.close();
    await tester.pumpAndSettle();
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(opened, isEmpty);
    await tapChatText(tester, '核对状态');
    expect(opened, [FeatureId.cgyy]);
    expect(service.prompts, ['预约研讨室']);
  });

  testWidgets('个人云盘结果未知时核对状态直达云盘页，不弹全量导航菜单', (tester) async {
    final service = ChatTestService();
    final utilities = <ShellUtility>[];
    await _open(
      tester,
      service,
      device: AssistantShell(
        current: () => true,
        hasBhpan: true,
        hasCloudPrint: true,
        tab: (_) {},
        utility: utilities.add,
        feature: (_) {},
      ),
    );
    await askChat(tester, '帮我创建一个文件夹用于收软件大作业');
    final emit = service.lastTools!.onTask;
    emit(
      const AiLedgerReceipt(
        1,
        'files_manage_drive',
        '个人云盘 / 软件大作业',
        AiLedgerState.uncertain,
        '请只读核对操作结果',
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.unknown));
    await service.output.close();
    await tester.pumpAndSettle();

    await tapChatText(tester, '核对状态');
    expect(utilities, [ShellUtility.bhpan]);
    expect(find.text('数据与隐私'), findsNothing);
    expect(find.byType(AiChatPage), findsNothing);
  });

  testWidgets('云盘与云打印结果同时未知时，核对状态仅列出云盘与云打印', (tester) async {
    final service = ChatTestService();
    final utilities = <ShellUtility>[];
    await _open(
      tester,
      service,
      device: AssistantShell(
        current: () => true,
        hasBhpan: true,
        hasCloudPrint: true,
        tab: (_) {},
        utility: utilities.add,
        feature: (_) {},
      ),
    );
    await askChat(tester, '取消打印并重命名文件');
    final emit = service.lastTools!.onTask;
    emit(
      const AiLedgerReceipt(
        1,
        'files_manage_drive',
        '实验报告.pdf',
        AiLedgerState.uncertain,
        '请只读核对操作结果',
      ),
    );
    emit(
      const AiLedgerReceipt(
        2,
        'files_manage_print',
        '实验报告.pdf',
        AiLedgerState.uncertain,
        '请只读核对操作结果',
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.unknown));
    await service.output.close();
    await tester.pumpAndSettle();

    await tapChatText(tester, '核对状态');
    expect(find.text('云盘'), findsOneWidget);
    expect(find.text('图书馆云打印'), findsOneWidget);
    expect(find.text('数据与隐私'), findsNothing);
    expect(find.text('设置'), findsNothing);
    expect(find.text('首页'), findsNothing);
    await tapChatText(tester, '图书馆云打印');
    expect(utilities, [ShellUtility.cloudPrint]);
  });

  testWidgets('兜底去原页办理菜单过滤非业务页面，仅保留业务入口', (tester) async {
    final service = ChatTestService()
      ..sendError = const AiException('无法处理这项组合');
    final utilities = <ShellUtility>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => AssistantEntry(
            service: service,
            device: () => AssistantShell(
              current: () => true,
              hasBhpan: true,
              pages: AssistantPages(
                context: context,
                openHub: (_, [_]) {},
                data: true,
                loans: true,
                diagnostics: () => 'diag',
              ),
              tab: (_) {},
              utility: utilities.add,
              feature: (_) {},
            ),
            child: Scaffold(
              body: Builder(
                builder: (context) =>
                    AssistantEntry.headerButton(context) ??
                    const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '综合办理');
    await tester.pumpAndSettle();

    await tapChatText(tester, '去原页办理');
    expect(find.text('数据与隐私'), findsNothing);
    expect(find.text('诊断信息'), findsNothing);
    expect(find.text('设置'), findsNothing);
    expect(find.text('关于'), findsNothing);
    expect(find.text('首页'), findsNothing);
    expect(find.text('按来源浏览'), findsNothing);
    expect(find.text('日程'), findsOneWidget);
    expect(find.text('云盘'), findsOneWidget);
    await tapChatText(tester, '云盘');
    expect(utilities, [ShellUtility.bhpan]);
  });
}
