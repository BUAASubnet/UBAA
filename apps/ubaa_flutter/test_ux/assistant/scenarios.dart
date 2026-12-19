import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_app/src/services/agent/runner.dart';

import 'driver.dart';

import 'package:flutter/material.dart' show TextField;

void main() {
  testWidgets('正式聊天经模拟校园读取作业、调整草稿、联动预约并提示续借中断', (tester) async {
    final driver = ChatDriver(tester);
    await driver.open();
    await driver.ask('请用一句话回答');
    expect(driver.savedAnswer, '收到。');
    await driver.ask('查看我的借阅');
    expect(driver.stack.server.loanAttempts, greaterThan(0));
    expect(driver.saved, isTrue);
    expect(driver.savedAnswer, '收到。');
    expect(driver.savedCards, hasLength(1));
    expect(driver.savedCards.single.kind, AiHistoryCardKind.loans);
    expect(driver.savedCards.single.rows.first.title, contains('拓扑学导论'));
    expect(find.text('查询在借图书'), findsNothing);
    await driver.tap(find.text('已调用 1 个工具'));
    expect(find.text('查询在借图书'), findsOneWidget);
    await driver.tap(find.text('已调用 1 个工具'));
    await driver.ask('找两天空档，拟个自习草稿');
    expect(find.text('调整草稿'), findsOneWidget);
    await driver.ask('第一项推迟半小时');
    expect(find.textContaining('2026-12-16T09:30:00'), findsWidgets);
    await driver.commitDraft();
    expect(find.text('执行回执 · 已核实生效'), findsNWidgets(2));
    final ops = driver.savedCards
        .where((card) => card.kind == AiHistoryCardKind.operation)
        .map((card) => card.rows.single.title)
        .toList();
    expect(ops, hasLength(2));
    expect(ops[0], allOf(contains('物理'), contains('已核实生效')));
    expect(ops[1], allOf(contains('数学'), contains('已核实生效')));
    await assignment(driver);
    await reservations(driver);
    await renewals(driver);
    expect(
      await tester.runAsync(() async {
        await _scenarios(driver);
        return true;
      }),
      isTrue,
    );
  });
}

Future<void> _scenarios(ChatDriver driver) async {
  final root = await Directory.systemTemp.createTemp('agent_');
  await driver.stack.server.bindConfigDir(root);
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
  const account = '0123456789abcdef0123456789abcdef';
  final client = await BridgeClient.open(configDir: root.path);
  await client.bindSharedAccount(scope: scope);
  final agenda = await BridgeAgendaStore.openShared(
    configDir: root.path,
    accountId: account,
    scope: scope,
  );
  final session = await BridgeAgentSession.open(
    client: client,
    agenda: agenda,
    scope: scope,
    config: BridgeAgentConfig(
      campus: BridgeAgentCampus.beijing,
      memoryEnabled: false,
      accountId: account,
      offline: true,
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
  } finally {
    session.dispose();
    agenda.dispose();
    client.dispose();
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
    interact: (need) => reply.future,
    onEvent: (event) {
      if (event.kind == BridgeAgentEventKind.finished && !waiting.isCompleted) {
        waiting.completeError(StateError('未收到确认请求'));
      }
    },
  );
  final turn = runner.run(
    () => session
        .startTurn(
          input: const BridgeAgentTurnInput(
            kind: BridgeAgentTurnKind.userMessage,
            text: '中断日程准备',
          ),
          limits: const BridgeAgentLimits(
            maxRounds: 3,
            maxTools: 3,
            maxRequests: 4,
          ),
        )
        .map((event) {
          if (event.need case final need?) {
            expect(need.kind, BridgeAgentNeedKind.confirm);
            expect(need.confirmations, isNotEmpty);
            waiting.complete(need.ticket);
          }
          return event;
        }),
  );
  final ticket = await waiting.future.timeout(const Duration(seconds: 10));
  await runner.cancel(supersede: supersede);
  const lateReply = BridgeAgentReply(
    kind: BridgeAgentReplyKind.confirm,
    approved: true,
  );
  reply.complete(lateReply);
  await turn;
  expect(
    await session.replyInteraction(ticket: ticket, reply: lateReply),
    isFalse,
  );
}

Future<void> assignment(ChatDriver driver) async {
  final school = driver.school;
  final before = school.assignmentDetails;
  final due = DateTime.parse(school.assignment(1)['zyjzsj']!)
      .toUtc()
      .add(const Duration(hours: 8, minutes: -30))
      .toIso8601String()
      .substring(0, 19);
  await driver.ask(
    '查实验作业 ${school.day(0)} 至 ${school.day(7)}，读矩阵练习要求后提前半小时提醒我',
    afterSend: () async {
      await driver.wait(find.text('确认办理'));
      expect(find.textContaining(due), findsWidgets);
      await driver.tap(find.text('确认办理'));
    },
  );
  expect(school.assignmentDetails, greaterThan(before));
  final ops = driver.savedCards
      .where((card) => card.kind == AiHistoryCardKind.operation)
      .toList();
  expect(ops.single.rows.single.title, contains('已核实生效'));
}

Future<void> reservations(ChatDriver driver) async {
  final school = driver.school;
  final days = [school.day(5), school.day(6)];
  await driver.ask(
    '预约两次研讨室 ${days.join(' 和 ')}，分别提前半小时提醒我准备材料',
    afterSend: () async {
      for (final day in days) {
        await driver.wait(find.text('学术研讨类'));
        for (final entry in {
          '联系电话': '10000000000',
          '预约主题': '讨论 $day',
          '参与人数': '2',
          '活动内容': '课程讨论',
          '参与人说明': '同组学生',
        }.entries) {
          final field = find.byWidgetPredicate(
            (widget) =>
                widget is TextField &&
                widget.decoration?.labelText == entry.key,
          );
          await driver.tester.ensureVisible(field);
          await driver.tester.enterText(field, entry.value);
          await driver.tester.pump();
        }
        await driver.tap(find.text('提交预约'));
        if (day == days.first) expect(find.text('确认办理'), findsNothing);
      }
      await driver.wait(find.text('确认办理'));
      for (final day in days) {
        expect(find.textContaining('${day}T13:30:00'), findsWidgets);
      }
      await driver.tap(find.text('确认办理'));
    },
  );
  expect(driver.stack.server.roomSubmitCount, 2);
  expect(
    driver.savedCards.where((card) => card.kind == AiHistoryCardKind.operation),
    hasLength(4),
  );
}

Future<void> renewals(ChatDriver driver) async {
  final school = driver.school..interruptSecondRenewal = true;
  final server = driver.stack.server;
  await driver.ask(
    '三本书都续借',
    afterSend: () async {
      await driver.tap(find.text('确认办理'));
    },
  );
  expect(server.renewAttempts, 2);
  expect(school.renewedCopies, ['copy28', 'copy45']);
  expect(find.text('执行回执 · 结果未知，请勿重复提交，可前往原页或通过查询确认'), findsOneWidget);
  expect(find.text('执行回执 · 办理失败'), findsOneWidget);
  expect(find.text('只读核对'), findsNothing);
  expect(find.textContaining('前项结果未知，已停止后续提交'), findsOneWidget);
}
