import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/account/me.dart';
import 'package:ubaa_app/src/ui/app/navigation/shell_utility.dart';
import 'package:ubaa_app/src/ui/features/assistant/assistant_shell.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat_message.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat_task.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat_tools.dart';
import 'package:ubaa_app/src/ui/features/assistant/entry.dart';
import 'package:ubaa_app/ui.dart';

import 'harness.dart';

class _StubMailService implements MailService {
  MailBindingStatus status = const MailBindingStatus(
    aliases: ['alice@buaa.edu.cn'],
    bound: true,
    email: 'student@buaa.edu.cn',
    bindingEpoch: 7,
  );

  @override
  Future<MailBindingStatus> bindingStatus() async => status;

  @override
  Future<MailBindingStatus> addAlias({
    required int bindingEpoch,
    required String alias,
  }) async => status = MailBindingStatus(
    aliases: [...status.aliases, alias],
    bound: status.bound,
    email: status.email,
    bindingEpoch: status.bindingEpoch,
  );

  @override
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  }) async => status = MailBindingStatus(
    aliases: status.aliases
        .where((item) => item.toLowerCase() != alias.toLowerCase())
        .toList(growable: false),
    bound: status.bound,
    email: status.email,
    bindingEpoch: status.bindingEpoch,
  );

  @override
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async =>
      const MailSendOutcome(status: MailSendStatus.sent, messageId: 'id');

  @override
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) async => const MailDraftSaved(folder: 'Drafts');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MailAccess _stubMailAccess() {
  final svc = _StubMailService();
  return MailAccess(
    service: svc,
    ensureRestored: () async => svc.status,
    bind: (_, _) async => svc.status,
    unbind: () async {},
    addAlias: (alias) =>
        svc.addAlias(bindingEpoch: svc.status.bindingEpoch, alias: alias),
    removeAlias: (alias) =>
        svc.removeAlias(bindingEpoch: svc.status.bindingEpoch, alias: alias),
    openExternalUrl: (_) async => true,
  );
}

void main() {
  test('AssistantShell 注册 mail 入口并路由到 ShellUtility.mail', () {
    ShellUtility? opened;
    final shell = AssistantShell(
      current: () => true,
      utility: (value) => opened = value,
      hasMail: true,
    );
    expect(shell.links, contains('mail'));
    shell.links['mail']!.open();
    expect(opened, ShellUtility.mail);
  });

  testWidgets('我的页未读邮件卡片点击触发 onOpenMail', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: MeView(
            user: const UserSummary(username: '20260001'),
            overview: CampusAccountOverview(
              metrics: CampusSection.ready(
                CampusMetrics(
                  networkBalance: null,
                  cardBalance: null,
                  unreadMail: CampusMetricValue(
                    3,
                    fetchedAt: DateTime(2026, 12, 27),
                  ),
                  borrowedBooks: null,
                  cloudStorageRemaining: null,
                ),
              ),
            ),
            onOpenMail: () => tapped++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('me-metric-mail')));
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets('助手邮件确认卡只读预览，点击去写信页修改后立即取消确认并打开预填写信页', (tester) async {
    final service = ChatTestService();
    final mailAccess = _stubMailAccess();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: AssistantEntry(
          service: service,
          device: () => AssistantShell(
            current: () => true,
            hasMail: true,
            mailAccess: mailAccess,
            utility: (_) {},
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
    );
    await tester.pumpAndSettle();
    await pressChatButton(tester, '打开 UBAA 助手');
    await askChat(tester, '帮我给老师发一封请假邮件');

    AiApprovalDecision? receivedDecision;
    final draft = AiMailDraftProposal(
      sender: 'student@buaa.edu.cn',
      bindingEpoch: 7,
      send: true,
      request: const MailComposeRequest(
        from: 'alice@buaa.edu.cn',
        to: ['prof@buaa.edu.cn'],
        cc: ['ta@buaa.edu.cn'],
        subject: '关于周五课程请假',
        body: '老师您好，因参加学术会议申请请假一次。',
        replyAll: false,
        attachments: [
          MailComposeAttachment(
            filename: 'proof.pdf',
            path: '/tmp/fixture-proof.pdf',
          ),
        ],
      ),
    );

    service.lastTools!.onTask(
      AiTaskApproval.structured(
        operation: '发送校园邮件',
        accept: '确认发送',
        reject: '取消',
        items: [
          AiApprovalItem(
            target: '发送给 prof@buaa.edu.cn',
            consequence: '发送后不可撤回',
            tool: 'mail_compose',
            mail: draft,
          ),
        ],
        respondDecision: (decision) => receivedDecision = decision,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('发送后不可撤回'), findsOneWidget);
    expect(find.textContaining('alice@buaa.edu.cn'), findsOneWidget);
    expect(find.textContaining('prof@buaa.edu.cn'), findsOneWidget);
    expect(find.textContaining('ta@buaa.edu.cn'), findsOneWidget);
    expect(find.textContaining('关于周五课程请假'), findsOneWidget);
    expect(find.text('proof.pdf'), findsOneWidget);

    await tester.tap(
      find.byKey(const ValueKey('assistant-mail-edit-in-compose')),
    );
    await tester.pumpAndSettle();

    // 必须立即向 Agent 返回取消，并打开预填好发件人（draft.request.from ?? draft.sender）的 MailComposePage
    expect(receivedDecision, isNotNull);
    expect(receivedDecision!.approved, isFalse);
    expect(find.byType(MailComposePage), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('mail-sender-chip-alice@buaa.edu.cn')),
          )
          .selected,
      isTrue,
    );
    expect(find.text('prof@buaa.edu.cn'), findsOneWidget);
    expect(find.text('ta@buaa.edu.cn'), findsOneWidget);
    expect(find.text('关于周五课程请假'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('proof.pdf'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('proof.pdf'), findsOneWidget);
  });

  testWidgets('助手邮件回执卡精确展示 4 种 MailSendStatus 终态', (tester) async {
    final cases = <(MailSendStatus, AiLedgerState, String)>[
      (MailSendStatus.sent, AiLedgerState.succeeded, '已发送并保存至已发送箱'),
      (
        MailSendStatus.sentWithoutSavedCopy,
        AiLedgerState.succeeded,
        '已发送但未保存副本',
      ),
      (
        MailSendStatus.sentCopyUncertain,
        AiLedgerState.succeeded,
        '已发送箱保存状态不确定',
      ),
      (MailSendStatus.outcomeUnknown, AiLedgerState.uncertain, '切勿重复发送'),
    ];

    for (final (status, ledgerState, expected) in cases) {
      final turn = AiChatTurn(
        '发信',
        primaryProfile,
        AiToolProgress(),
        dedicated: false,
      );
      turn.task = ChatTaskView()
        ..receive(
          AiLedgerReceipt(
            1,
            'mail_compose',
            '收件人：prof@buaa.edu.cn',
            ledgerState,
            null,
            actionLabel: '发送邮件',
            mailStatus: status,
          ),
        );
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: ChatTaskPanel(
              turn: turn,
              active: false,
              onAnswer: (_, _) {},
              onLogin: (_) {},
              openOriginal: (_) => null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining(expected),
        findsOneWidget,
        reason: 'status=$status',
      );
      if (status == MailSendStatus.outcomeUnknown) {
        expect(find.textContaining('北航邮箱默认未开启自动存件'), findsOneWidget);
      }
    }
  });

  testWidgets('助手邮件确认卡 consumePending 未成功消费时不打开写信页', (tester) async {
    final turn = AiChatTurn(
      '帮我发邮件',
      primaryProfile,
      AiToolProgress(),
      dedicated: false,
    );
    var composeOpened = 0;
    AiApprovalDecision? receivedDecision;
    final draft = AiMailDraftProposal(
      sender: 'student@buaa.edu.cn',
      bindingEpoch: 7,
      send: true,
      request: const MailComposeRequest(
        to: ['prof@buaa.edu.cn'],
        cc: [],
        subject: '测试主题',
        body: '测试正文',
        replyAll: false,
        attachments: [],
      ),
    );
    turn.task = ChatTaskView()
      ..receive(
        AiTaskApproval.structured(
          operation: '发送校园邮件',
          accept: '确认发送',
          reject: '取消',
          items: [
            AiApprovalItem(
              target: '发送给 prof@buaa.edu.cn',
              consequence: '发送后不可撤回',
              tool: 'mail_compose',
              mail: draft,
            ),
          ],
          respondDecision: (decision) => receivedDecision = decision,
        ),
      );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: ChatTaskPanel(
            turn: turn,
            active: true,
            // 模拟 consumePending / _consume 早退（不调用 respond）
            onAnswer: (_, _) {},
            onLogin: (_) {},
            openOriginal: (_) => null,
            onOpenMailCompose: (_) => composeOpened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('assistant-mail-edit-in-compose')),
    );
    await tester.pumpAndSettle();

    expect(receivedDecision, isNull);
    expect(composeOpened, 0);
  });
}
