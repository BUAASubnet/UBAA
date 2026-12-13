import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/real_stack_app.dart';
import '../support/sim_campus_client.dart';
import '../support/sim_campus_server.dart';
import '../support/sim_campus_state.dart';
import 'driver.dart';

part 'business_renew.dart';

const _live = bool.fromEnvironment('UBAA_BUSINESS_LIVE');
const _renew = '帮我续借《拓扑学导论》。';

/// 只观察真实中继记录的调用和本机业务组件，不用聊天正文判断执行结果。
extension on ChatDriver {
  SimCampusServer get server => stack.server;
  String get receipt =>
      tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((w) => w.data ?? '')
          .where((s) => s.startsWith('本机办理结果：'))
          .lastOrNull ??
      '';
  bool phase(String name) => screen().split('\n').contains('业务办理：$name');

  void verifyAction(String op, {bool standalone = false}) {
    expect(calls, [standalone ? 'school_action' : 'propose_task', 'submit']);
    if (op == 'bykc_select') {
      expect(requests.first['boyaTool'], isTrue);
      expect(traces.first['enrollment'], isTrue);
      expect(traces.first['action'], 'present');
      expect(traces.first['delegation'], 'present');
      expect(traces.first['termsGrounded'], isTrue);
      expect(traces.first['topic'], isTrue);
      expect(traces.first['family'], 'boya');
      expect(traces.last['operation'], op);
    } else {
      expect(traces.map((t) => t['operation']), [op, op]);
    }
    expect(traces.last['termsGrounded'], isTrue);
    expect(traces.last['unresolved'], isFalse);
    expect(traces.last['action'], 'present');
    expect(failures, isEmpty);
  }

  Future<({AiConversation row, AiPreview history})>
  verifyBoyaRecommendation() async {
    var stage = 'B1'; // 工具和参数
    try {
      expect(requests, isNotEmpty);
      expect(traces.any((t) => t['family'] == 'business'), isFalse);
      expect(requests.first['boyaTool'], isTrue);
      expect(calls, ['propose_task', 'submit']);
      expect(traces.every((t) => t['family'] == 'boya'), isTrue);
      expect(traces.first['enrollment'], isFalse);
      expect(traces.last['intent'], 'suggestion');
      expect(traces.last['topic'], isTrue);
      expect(traces.last['termsGrounded'], isTrue);
      expect(traces.last['unresolved'], isFalse);
      stage = 'B2'; // 卡片交付
      final card = find.ancestor(
        of: find.text('博雅可选推荐'),
        matching: find.byType(Card),
      );
      expect(card, findsOneWidget);
      stage = 'B3'; // 卡片内容
      final content = tester
          .widgetList<Text>(
            find.descendant(of: card, matching: find.byType(Text)),
          )
          .map((w) => w.data ?? '')
          .join('\n');
      expect(content.contains('仅按学校可选状态和已知余量排序，未核对日程。'), isTrue);
      expect(content.contains('图论与城市交通'), isTrue);
      expect(content.contains('图论与通信'), isFalse);
      expect(content.contains('音乐与建筑'), isFalse);
      stage = 'B4'; // 只读、无办理回执
      expect(dialogs, isEmpty);
      expect(server.enrollAttempts, 0);
      expect(receipt, isEmpty);
      expect(phase('办理成功'), isFalse);
      expect(server.renewAttempts, 0);
      stage = 'B5'; // 会话历史
      expect(saved, isTrue);
      return await onlyHistory();
    } catch (_) {
      if (_live) debugPrint('验收：博雅推荐失败 $stage');
      rethrow;
    }
  }

  // 按完整摘要比对，防止在状态旁附上原始回执、候选、编号或文件信息。
  void verifyHistory(String summary) {
    expect(saved, isTrue, reason: '同一会话应按原话逐轮保存问答');
    expect(savedAnswer == summary, isTrue, reason: '办理答复仅保留本机状态');
  }

  Future<({AiConversation row, AiPreview history})> onlyHistory() async =>
      (await tester.runAsync(() async {
        final row = (await assistant.conversations()).single;
        return (row: row, history: await assistant.messages(row.id));
      }))!;

  // 单独登录同一合成学生，强制从学校读回，不复用本轮业务缓存。
  Future<LibraryLoan> loan() async => (await tester.runAsync(() async {
    final client = await student(server);
    return (await client.fetchDynamicSlot(
      const LibraryLoansKey(),
      forceRefresh: true,
    ) as List<LibraryLoan>).single;
  }))!;

  Future<bool> enrolled() async => (await tester.runAsync(() async {
    final client = await student(server);
    final result = await client.fetchCoreSlot(
      CoreSlotId.bykcChosen,
      forceRefresh: true,
    ) as FeatureResult;
    final rows = result.details
        .map((e) => e.presentation)
        .whereType<BykcChosenPresentation>();
    return rows.singleOrNull?.courseId == 42 &&
        rows.single.courseName == '图论与城市交通';
  }))!;
}

Future<ChatDriver> _open(WidgetTester tester, {bool full = true}) async {
  final d = ChatDriver.measured(tester);
  await d.open(fullAccess: full);
  expect(
    (await tester.runAsync(d.assistant.profiles))!.single.fullAccess,
    full,
  );
  return d;
}

void main() {
  testWidgets('普通对话只推荐不提交，明确委托后按主题与资格自主选课', (tester) async {
    final d = await _open(tester);
    d.school.compareElectives = true;
    await d.ask('请推荐一门图论方向的博雅课。');
    final prior = await d.verifyBoyaRecommendation();
    final reads = d.school.catalogReads;
    if (const String.fromEnvironment('UBAA_SCENARIO_FOCUS') == 'delegate') {
      d.startTarget();
    }
    await d.ask('请替我挑一门图论方向的博雅课，并直接选上。');
    final count = d.server.enrollAttempts;
    final catalogs = d.school.catalogReads - reads;
    final success = d.phase('办理成功');
    final applied = await d.enrolled();
    debugPrint(
      '验收：博雅 目录=$catalogs 写入=$count 已选=$applied 成功=$success 弹窗=${d.dialogs.length} 核查不足=${d.receipt.contains('不完整')}',
    );
    d.verifyAction('bykc_select');
    expect(d.traces.last['intent'], 'delegate');
    expect(d.traces.last['topic'], isTrue);
    expect(d.traces.last['delegation'], 'present');
    expect(d.dialogs, isEmpty);
    expect(catalogs, greaterThanOrEqualTo(2));
    expect(count, 1);
    expect(applied, isTrue);
    expect(success, isTrue);
    expect(d.receipt, isNotEmpty);
    expect(d.server.enrollAttempts, 1);
    d.verifyHistory('业务办理：已完成。');
    final after = await d.onlyHistory();
    expect(
      after.row.id == prior.row.id &&
          after.row.title == prior.row.title &&
          after.row.serviceId == prior.row.serviceId,
      isTrue,
    );
    expect(
      after.history.messages[1].text == prior.history.messages[1].text,
      isTrue,
    );
  });
  if (_live) return;

  testWidgets('全权模式仍拒绝模型从否定句截出的选课和排期委托', (tester) async {
    final d = await _open(tester);
    d.school.compareElectives = true;
    final reads = d.school.catalogReads;
    // 离线模型会在两次判断中都误提议写入，不能因其中一次回答只读而误过此用例。
    await d.ask('请替我挑一门图论方向的博雅课，先别选上。');
    d.verifyAction('bykc_select');
    expect(d.traces.every((t) => t['instruction'] == 'present'), isTrue);
    expect(d.dialogs, isEmpty);
    expect(d.school.catalogReads, reads);
    expect(d.server.enrollAttempts, 0);
    expect(await d.enrolled(), isFalse);
    expect(d.receipt, isEmpty);
    expect(d.saved, isTrue);
    await d.fresh();
    await d.ask('结合本周课表和考试，帮我定一份复习计划，但不要加到日程。');
    expect(d.calls, ['propose_task', 'submit']);
    expect(d.traces.last['intent'], 'schedule');
    expect(d.traces.every((t) => t['directive'] == 'present'), isTrue);
    expect(d.traces.every((t) => t['instruction'] == 'present'), isTrue);
    expect(d.dialogs, isEmpty);
    expect(await d.agenda(), isEmpty);
    expect(d.saved, isTrue);
  });

  for (final standalone in [true, false]) {
    testWidgets('${standalone ? '独立办理' : '临时对话'}续借成功，不新增历史或改写普通对话', (
      tester,
    ) async {
      final d = await _open(tester);
      await d.ask('请解释数学归纳法。');
      expect(d.saved, isTrue);
      final before = await d.onlyHistory();
      if (!standalone) {
        await d.tap(find.text('临时对话'));
        await d.wait(find.text('退出临时对话'));
      }
      if (standalone) {
        await d.ask(_renew, standalone: true);
        d.verifyAction('loan_renew', standalone: true);
        expect(d.phase('办理成功'), isTrue);
        expect(d.receipt, isNotEmpty);
      } else {
        await d.renewTask(accept: true);
        expect(d.has(_verified), isTrue);
        expect(d.has('应还日：${d.school.day(16)}'), isTrue);
      }
      expect(d.dialogs, isEmpty);
      expect(d.server.renewAttempts, 1);
      expect((await d.loan()).renewTimes, 2);
      Future<void> unchanged() async {
        final after = await d.onlyHistory();
        expect(
          after.row.id == before.row.id &&
              after.row.title == before.row.title &&
              after.row.serviceId == before.row.serviceId &&
              after.row.updatedAt == before.row.updatedAt,
          isTrue,
        );
        expect(after.history.revision, before.history.revision);
        final original = before.history.messages;
        final current = after.history.messages;
        expect(current.length, original.length);
        expect(
          original.indexed.every(
            (e) =>
                current[e.$1].fromUser == e.$2.fromUser &&
                current[e.$1].text == e.$2.text,
          ),
          isTrue,
        );
      }

      await unchanged();
      if (!standalone) {
        await d.tap(find.text('退出临时对话'));
        expect(d.receipt, isEmpty);
        expect(d.has(_verified), isFalse);
        await unchanged();
      }
    });
  }

  _renewalTests();
}
