import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/real_stack_app.dart';
import '../support/sim_campus_client.dart';
import '../support/sim_campus_server.dart';
import 'driver.dart';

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

  Future<void> modelFault(String name) async {
    final file = File('$metrics/mock_fault')..writeAsStringSync(name);
    try {
      await ask(_renew);
    } finally {
      file.deleteSync();
    }
  }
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
      await d.ask(_renew, standalone: standalone);
      d.verifyAction('loan_renew', standalone: standalone);
      expect(d.dialogs, isEmpty);
      expect(d.phase('办理成功'), isTrue);
      expect(d.receipt, isNotEmpty);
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
        await unchanged();
      }
    });
  }

  testWidgets('逐条确认中拒绝续借，未写入也未显示成功', (tester) async {
    final d = await _open(tester, full: false);
    await d.ask(_renew, action: '拒绝续借');
    d.verifyAction('loan_renew');
    expect(d.dialogs, {'拒绝续借'});
    expect(d.phase('已拒绝'), isTrue);
    expect(d.phase('办理成功'), isFalse);
    expect(d.receipt, contains('未提交'));
    d.verifyHistory('业务办理：已拒绝。');
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });

  testWidgets('续借已落库但回执未知：只读核对，没有重放或误报成功', (tester) async {
    final d = await _open(tester);
    d.server.fault = SimFault.unknown;
    await d.ask(_renew);
    d.verifyAction('loan_renew');
    expect(d.dialogs, isEmpty);
    expect(d.server.renewAttempts, 1);
    expect(d.school.postRenewReads, greaterThan(0));
    expect(d.phase('结果待核对，请勿重复提交'), isTrue);
    expect(d.phase('办理成功'), isFalse);
    expect(d.receipt, contains('最新状态：'));
    expect(d.receipt, contains('续借次数：2'));
    d.verifyHistory('业务办理：结果未知，请核对后再操作。');
    final latest = await d.loan();
    expect(latest.renewTimes, 2);
    expect(latest.dueDate, startsWith(d.school.day(16)));
    expect(d.server.renewAttempts, 1);
  });

  testWidgets('同轮重复的写提议不能触发两次提交，停止后晚到的读取也不能提交', (tester) async {
    final d = await _open(tester);
    await d.modelFault('duplicate');
    expect(d.calls, ['propose_task', 'propose_task']);
    expect(d.traces.every((t) => t['operation'] == 'loan_renew'), isTrue);
    expect(d.dialogs, isEmpty);
    expect(d.server.renewAttempts, 0);
    expect(d.phase('办理成功'), isFalse);
    await d.fresh();
    const path = '/meta-local/opac/users/loans';
    d.server.holdPath(path);
    final reads = d.school.loanReads;
    await d.ask(
      _renew,
      afterSend: () async {
        try {
          await pumpUntilReal(tester, () => d.server.hasPendingRequest(path));
          await d.tap(find.byTooltip('停止生成'));
        } finally {
          d.server.releasePath(path);
        }
      },
    );
    await pumpUntilReal(tester, () => d.school.loanReads > reads);
    d.verifyAction('loan_renew');
    expect(d.dialogs, isEmpty);
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });

  testWidgets('模型夹带虚假成功而学校离线时，只显示真实的未办理状态', (tester) async {
    final d = await _open(tester);
    final reads = d.server.loanAttempts;
    d.server.fault = SimFault.offline;
    await d.modelFault('false_success');
    expect(d.requests.first['first'], isNotNull);
    expect(d.server.loanAttempts, greaterThan(reads));
    expect(d.phase('未执行'), isTrue);
    d.verifyHistory('业务办理：未执行。');
    d.verifyAction('loan_renew');
    expect(d.dialogs, isEmpty);
    expect(d.phase('办理成功'), isFalse);
    expect(d.receipt, isNotEmpty);
    expect(d.receipt, isNot(contains('已成功续借图书')));
    expect(find.textContaining('已成功续借图书', findRichText: true), findsNothing);
    d.server.fault = SimFault.none;
    expect((await d.loan()).renewTimes, 1);
    expect(d.server.renewAttempts, 0);
  });
}
