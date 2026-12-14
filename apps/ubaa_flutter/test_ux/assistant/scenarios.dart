import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/src/services/agent/runner.dart';

import 'driver.dart';
import 'agent_school.dart';

void main() {
  testWidgets('正式聊天入口保存流式回答，拒绝借阅权限不触发业务', (tester) async {
    final driver = ChatDriver(tester);
    await driver.open();
    await driver.ask('请用一句话回答');
    expect(driver.savedAnswer, '收到。');
    await driver.ask(
      '查看我的借阅',
      afterSend: () async {
        await driver.tap(find.text('不允许'));
      },
    );
    expect(driver.saved, isTrue);
    expect(driver.stack.server.loanAttempts, 0);
    await driver.ask(
      '再查看我的借阅',
      once: true,
      afterSend: () => driver.tap(find.text('仅本次')),
    );
    expect(driver.stack.server.loanAttempts, greaterThan(0));
    expect(driver.saved, isTrue);
    expect(driver.savedAnswer, '已结束本次分析，未保留明细。');
    expect(driver.savedCards, isEmpty);
    await driver.ask('找两天空档，拟个自习草稿');
    expect(find.text('调整草稿'), findsOneWidget);
    await driver.ask('第一项推迟半小时');
    expect(find.textContaining('2026-12-16T09:30:00'), findsWidgets);
    await driver.ask(
      '两项都创建',
      afterSend: () async {
        await driver.wait(find.text('确认办理'));
        expect(find.textContaining('物理'), findsWidgets);
        expect(find.textContaining('数学'), findsWidgets);
        await driver.tap(find.text('确认办理'));
      },
    );
    expect(find.text('执行回执 · 已核实生效'), findsNWidgets(2));
    expect(driver.savedCards.map((card) => card.rows.single.title), [
      '第 1 项 · 已核实生效',
      '第 2 项 · 已核实生效',
    ]);
    expect(
      await tester.runAsync(() async {
        await _scenarios();
        return true;
      }),
      isTrue,
    );
  });
}

Future<void> _scenarios() async {
  final root = await Directory.systemTemp.createTemp('agent_');
  for (final entry in {
    'materials.lock': '',
    'transaction.v1': 'UBAA1:C',
    'account-generation.v1': 'UBAA1:1',
  }.entries) {
    await File('${root.path}/${entry.key}').writeAsString(entry.value);
  }
  final scope = await BridgeSharedAccount.capture(
    directory: root.path,
    generation: BigInt.one,
    retainSession: false,
  );
  final session = await BridgeAgentSession.open(
    scope: scope,
    config: BridgeAgentConfig(
      campus: BridgeAgentCampus.beijing,
      accountId: '合成',
      authGeneration: BigInt.one,
      sessionId: '合成会话',
      baseUrl: 'http://127.0.0.1:${Platform.environment['UBAA_SCENARIO_PORT']}',
      model: 'demo',
      apiKey: Platform.environment['UBAA_SCENARIO_TOKEN']!,
    ),
  );
  try {
    await interrupt(session, supersede: false);
    await interrupt(session, supersede: true);
    await exercise(session);
  } finally {
    session.dispose();
    scope.dispose();
    await root.delete(recursive: true);
  }
}

Future<void> interrupt(
  BridgeAgentSession session, {
  required bool supersede,
}) async {
  final waiting = Completer<BridgeAgentTicket>();
  final reply = Completer<BridgeAgentReply>();
  final runner = AgentTurnRunner(
    session,
    valid: () async => true,
    interact: (need, resources) {
      waiting.complete(need.ticket);
      return reply.future;
    },
    host: (call, resources, valid) async => fail('未授权不得访问校园业务'),
    onEvent: (event) {
      if (event.kind == BridgeAgentEventKind.finished && !waiting.isCompleted)
        waiting.completeError(StateError('未收到授权请求'));
    },
  );
  final turn = runner.run(
    () => session.startTurn(
      prompt: '查看借阅',
      limits: const BridgeAgentLimits(
        maxRounds: 3,
        maxTools: 3,
        maxRequests: 4,
      ),
    ),
  );
  final ticket = await waiting.future.timeout(const Duration(seconds: 10));
  await runner.cancel(supersede: supersede);
  const lateReply = BridgeAgentReply(
    kind: BridgeAgentReplyKind.permission,
    decision: BridgeAgentDecision.allowAlways,
  );
  reply.complete(lateReply);
  await turn;
  expect(
    await session.replyInteraction(ticket: ticket, reply: lateReply),
    isFalse,
  );
}

Future<void> exercise(BridgeAgentSession session) async {
  final school = AgentSchool();
  final cards = <BridgeAgentCard>[];
  final grants = <String>[];
  final approvals = <int>[];
  final events = <BridgeAgentEvent>[];
  final runner = AgentTurnRunner(
    session,
    valid: () async => true,
    onEvent: (event) {
      events.add(event);
      if (event.card case final card?) cards.add(card);
    },
    interact: (need, resources) async {
      if (need.category case final category?) {
        grants.add(category.name);
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.permission,
          decision: BridgeAgentDecision.allowOnce,
        );
      }
      expect(need.kind, BridgeAgentNeedKind.confirm);
      approvals.add(need.confirmations.length);
      return const BridgeAgentReply(
        kind: BridgeAgentReplyKind.confirm,
        approved: true,
      );
    },
    host: (call, resources, valid) async => school.reply(call),
  );
  Future<void> ask(String prompt) async {
    events.clear();
    cards.clear();
    grants.clear();
    await runner.run(
      () => session.startTurn(
        prompt: prompt,
        limits: const BridgeAgentLimits(
          maxRounds: 12,
          maxTools: 20,
          maxRequests: 14,
        ),
      ),
    );
    expect(events.last.failure, isNull, reason: prompt);
    expect(events.last.usage?.usedEphemeralOnce, isTrue, reason: prompt);
    expect(
      events.map((event) => event.kind),
      contains(BridgeAgentEventKind.textDelta),
    );
  }

  await ask('查实验作业，读要求后提前半小时提醒我');
  expect(grants, containsAll(['assignments', 'assignment_body']));
  expect(school.created.single.start, '2026-12-16T09:30:00');
  await ask('找两天空档，拟个自习草稿');
  expect(cards.last.items, hasLength(2));
  await ask('第一项推迟半小时');
  expect(cards.last.items.first.start, '2026-12-16T09:30:00');
  await ask('两项都创建');
  expect(school.created, hasLength(3));
  expect(approvals, contains(2));
  await ask('预约两间研讨室，然后把三本书续借');
  expect(school.rooms, hasLength(2));
  expect(school.renewed, 2);
  final receipts = cards
      .map((card) => card.receipt)
      .whereType<BridgeAgentReceiptView>()
      .toList();
  expect(
    receipts.where((row) => row.state == BridgeAgentWriteState.verified),
    hasLength(3),
  );
  expect(
    receipts.map((row) => row.state),
    containsAll([BridgeAgentWriteState.unknown, BridgeAgentWriteState.notSent]),
  );
  expect(receipts.map((row) => row.operation).toSet(), hasLength(5));
  final unknown = receipts.singleWhere(
    (row) => row.state == BridgeAgentWriteState.unknown,
  );
  grants.clear();
  cards.clear();
  await runner.run(
    () => session.checkOperation(
      tool: unknown.tool,
      operation: unknown.operation,
    ),
  );
  expect(grants, contains('library_loans'));
  expect(cards.single.receipt?.operation, unknown.operation);
  expect(cards.single.receipt?.state, BridgeAgentWriteState.verified);
  expect(school.renewed, 2);
}
