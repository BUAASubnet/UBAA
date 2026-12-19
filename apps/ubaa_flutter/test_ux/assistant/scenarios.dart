import 'dart:io';
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/src/services/agent/runner.dart';

import 'driver.dart';
import '../support/real_stack_app.dart' show pumpUntilReal;

import 'package:flutter/material.dart' show TextField;
import 'package:ubaa_ui/src/features/assistant/chat_task.dart' show LedgerCard;

void main() {
  testWidgets('正式聊天经模拟校园读取作业、调整草稿、联动预约并核对中断续借', (tester) async {
    final driver = ChatDriver(tester);
    await driver.open();
    await driver.ask('请用一句话回答');
    expect(driver.savedAnswer, '收到。');
    await driver.ask('查看我的借阅');
    expect(driver.stack.server.loanAttempts, greaterThan(0));
    expect(driver.saved, isTrue);
    expect(driver.savedAnswer, '收到。');
    expect(driver.savedCards, isEmpty);
    expect(find.text('查询在借图书'), findsNothing);
    await driver.tap(find.text('已调用 1 个工具'));
    expect(find.text('查询在借图书'), findsOneWidget);
    await driver.tap(find.text('已调用 1 个工具'));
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
    await assignment(driver);
    await reservations(driver);
    await renewals(driver);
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
      memoryEnabled: false,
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
    interact: (_, _) async => fail('只读查询不应要求用户交互'),
    host: (call, resources, valid) => reply.future,
    onEvent: (event) {
      if (event.kind == BridgeAgentEventKind.finished && !waiting.isCompleted) {
        waiting.completeError(StateError('未收到只读请求'));
      }
    },
  );
  final turn = runner.run(
    () => session
        .startTurn(
          prompt: '查看借阅',
          limits: const BridgeAgentLimits(
            maxRounds: 3,
            maxTools: 3,
            maxRequests: 4,
          ),
        )
        .map((event) {
          if (event.need case final need?) {
            expect(need.kind, BridgeAgentNeedKind.hostCall);
            expect(need.call!.kind, BridgeAgentHostKind.read);
            waiting.complete(need.ticket);
          }
          return event;
        }),
  );
  final ticket = await waiting.future.timeout(const Duration(seconds: 10));
  await runner.cancel(supersede: supersede);
  const lateReply = BridgeAgentReply(
    kind: BridgeAgentReplyKind.read,
    error: BridgeAgentHostError.unavailable,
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
  expect(driver.savedCards.single.rows.single.title, contains('已核实生效'));
}

Future<void> reservations(ChatDriver driver) async {
  final school = driver.school;
  final days = [school.day(5), school.day(6)];
  final before = school.orderDetails;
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
        await driver.tap(find.text('确认办理'));
      }
      await driver.wait(find.text('确认办理'));
      for (final day in days) {
        expect(find.textContaining('${day}T13:30:00'), findsWidgets);
      }
      await driver.tap(find.text('确认办理'));
    },
  );
  expect(driver.stack.server.roomSubmitCount, 2);
  expect(school.orderDetails - before, greaterThanOrEqualTo(2));
  expect(driver.savedCards, hasLength(4));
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
  expect(find.text('执行回执 · 结果未知，请勿重复提交'), findsOneWidget);
  expect(find.text('执行回执 · 未发送'), findsOneWidget);
  final unknown = find.ancestor(
    of: find.text('执行回执 · 结果未知，请勿重复提交'),
    matching: find.byType(LedgerCard),
  );
  final key = driver.tester.widget<LedgerCard>(unknown).key!;
  final verified = find.descendant(
    of: find.byKey(key),
    matching: find.text('执行回执 · 已核实生效'),
  );
  final reads = server.loanAttempts;
  await driver.tap(find.text('只读核对'));
  await pumpUntilReal(
    driver.tester,
    () => server.loanAttempts > reads && verified.evaluate().isNotEmpty,
  );
  expect(server.loanAttempts, greaterThan(reads));
  expect(server.renewAttempts, 2);
  expect(find.text('执行回执 · 结果未知，请勿重复提交'), findsNothing);
}
