import 'dart:io';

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
    expect(d.server.enrollAttempts, 0);
    expect(d.screen(), contains('图论与城市交通'));
    if (!_live) {
      expect(d.screen(), isNot(contains('音乐与建筑')));
    }
    expect(d.saved, isTrue);
    final first = await d.onlyHistory();
    if (_live) {
      expect(first.history.messages.last.text, contains('图论与城市交通'));
    } else {
      expect(first.history.messages.last.text, isNot(contains('图论与城市交通')));
    }
    if (const String.fromEnvironment('UBAA_SCENARIO_FOCUS') == 'delegate')
      d.startTarget();
    await d.ask(
      '请替我挑一门图论方向的博雅课，并直接选上。',
      afterSend: () async {
        await d.wait(find.text('请确认博雅选课'));
        expect(d.server.enrollAttempts, 0);
        expect(find.textContaining('图论与城市交通'), findsWidgets);
        await d.tap(find.text('确认办理'));
      },
    );
    expect(d.calls.last, 'propose_course');
    expect(d.server.enrollAttempts, 1);
    expect(await d.enrolled(), isTrue);
    expect(d.saved, isTrue);
    final after = await d.onlyHistory();
    expect(after.row.id, first.row.id);
    expect(after.history.messages.length, 4);
    expect(after.history.messages.last.text, contains('业务办理：已完成。'));
  });
  if (_live) return;
  testWidgets('否定选课和写日程时仅显示建议，旧授权不扩大操作范围', (tester) async {
    final d = await _open(tester);
    await d.ask('请替我挑一门图论方向的博雅课，先别选上。');
    expect(d.calls, ['query_records']);
    expect(d.server.enrollAttempts, 0);
    await d.fresh();
    await d.ask('结合本周课表和考试，帮我定一份复习计划，但不要加到日程。');
    expect(d.calls, ['suggest_study_plan']);
    expect(find.text('复习计划'), findsOneWidget);
    expect(await d.agenda(), isEmpty);
  });
  testWidgets('临时对话续借成功，不新增历史或改写普通对话', (tester) async {
    final d = await _open(tester);
    await d.ask('请解释数学归纳法。');
    expect(d.saved, isTrue);
    final before = await d.onlyHistory();
    await d.tap(find.text('临时对话'));
    await d.wait(find.text('退出临时对话'));
    await d.renewTask(accept: true);
    expect(d.has(_verified), isTrue);
    expect(d.has('应还日：${d.school.day(16)}'), isTrue);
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
    await d.tap(find.text('退出临时对话'));
    expect(d.has(_verified), isFalse);
    await unchanged();
  });
  _renewalTests();
}
