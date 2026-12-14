import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/sim_campus_state.dart';
import '../support/sim_campus_client.dart';

import 'package:ubaa_app/ubaa_app.dart';

import 'driver.dart';
import 'task_cases.dart';

/// 业务只能通过首页、聊天输入和真实控件发起。另从账号库和模拟校园核实状态。
final class TaskChat {
  TaskChat(this.d, this.scenario, this.campus);
  final ChatDriver d;
  final TaskCase scenario;
  final SimTaskCampus campus;
  Iterable<TaskEndpoint> get endpoints => campus.calls.map((c) => c.endpoint);

  Future<void> run() => switch (scenario.name) {
    'boya-ui' || 'boya-decline-ui' => boyaInChat(),
    'branch-present-ui' || 'branch-empty-ui' => branch(),
    'ordered-course-ui' || 'ordered-unknown-ui' => ordered(),
    'periods-ui' => periods(),
    'guide-ui' => appGuide(),
    'memory-ui' => memory(),
    'evaluation-ui' => evaluations(),
    'schedule-ui' => schedule(),
    'study-ui' || 'study-pick-ui' => study(),
    'notice-ui' => notice(),
    'renew-ui' => renewInChat(),
    'book-no-id-ui' || 'book-ui' => bookInChat(),
    'read-once-ui' || 'read-always-ui' => authorizeInChat(),
    'renew-reauth-ui' || 'calendar-reauth-ui' => loginInChat(),
    _ => throw StateError('没有对应的聊天场景'),
  };

  Future<void> memory() async {
    await d.tester.runAsync(() async {
      final db = d.assistant.memories;
      await db.setEnabled(true);
      await db.save(
        kind: AiMemoryKind.learningExperience,
        topic: '高阶导数',
        text: '只看这行笔记\n从二阶导数开始复习。',
        study: const AiMemoryStudy(course: '本机课程名', favorite: true),
      );
      await db.save(kind: AiMemoryKind.preference, topic: '其他', text: '未选中的偏好');
    });
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('请确认保存到个人记忆'));
        expect((await d.memories()).length, 2);
        await d.tap(find.text('确认保存'));
      },
    );
    final saved = (await d.memories()).singleWhere((m) => m.topic == '复习时间');
    expect(saved.study?.studyWindow, (540, 660));
    await d.ask(
      '按我的高阶导数课堂收藏，建议我从哪儿开始？',
      afterSend: () async {
        await d.wait(find.textContaining('只将这条正文发给'));
        expect(find.textContaining('只看这行笔记'), findsOneWidget);
        await d.tap(find.text('同意发送'));
      },
    );
    expect(find.text('从二阶导数开始复习。', findRichText: true), findsWidgets);
    await d.ask(
      '还是把刚记的复习时间删了吧。',
      afterSend: () async {
        await d.wait(find.text('请确认删除记忆'));
        expect((await d.memories()).length, 3);
        await d.tap(find.text('确认删除'));
      },
    );
    expect(
      (await d.memories()).map((item) => item.topic),
      unorderedEquals(['高阶导数', '其他']),
    );
    scenario.checkRelay(null);
  }

  Future<void> periods() async {
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.textContaining('不发送作业正文'));
        expect(find.text('始终允许'), findsNothing);
        await d.tap(find.text('仅本次'));
        await d.wait(find.text('你想查哪个校区的空教室？'));
        expect(d.school.seen, containsAll(['SPOC', '希冀']));
        expect(d.school.seen, isNot(contains('教室')));
        expect(find.text('未完成作业'), findsWidgets);
        await d.tap(find.widgetWithText(ListTile, '学院路'));
      },
    );
    scenario.checkRelay(null);
    expect(d.school.seen, contains('教室'));
    expect(find.textContaining('Fixture Room'), findsWidgets);
    expect(find.textContaining('120 分钟'), findsWidgets);
    expect(find.textContaining('课间是否开放未知'), findsWidgets);
    expect(await d.agenda(), isEmpty);
  }

  Future<void> appGuide() async {
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('请确认深色模式'));
        await d.tap(find.text('确认执行'));
      },
    );
    scenario.checkRelay(null);
    expect(find.text('当前外观'), findsOneWidget);
    expect(find.textContaining('深色 ·'), findsOneWidget);
    expect(
      Theme.of(d.tester.element(find.text('当前外观'))).brightness,
      Brightness.dark,
    );
  }

  Future<void> evaluations() async {
    d.school.twoEvaluations = true;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('请确认提交 2 门评教'));
        expect(d.school.evaluations, isEmpty);
        expect(find.textContaining('评教提交后不可修改'), findsOneWidget);
        await d.tap(find.text('确认办理'));
      },
    );
    scenario.checkRelay(null);
    expect(d.school.evaluations, ['FIX-2', 'FIX-1']);
    final checked = await d.tester.runAsync(() async {
      final client = await student(d.stack.server);
      final list = await client.fetchCoreSlot(
        CoreSlotId.evaluation,
        forceRefresh: true,
      ) as FeatureResult;
      return list.details
          .map((d) => d.presentation)
          .whereType<EvaluationCoursePresentation>()
          .where((item) => item.isEvaluated)
          .length;
    });
    expect(checked, 2);
  }

  Future<void> ordered() async {
    final server = d.stack.server;
    final enroll = scenario.name == 'ordered-course-ui';
    if (!enroll) {
      campus.failRenewalCheck = true;
      server.fault = SimFault.unknown;
    }
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text(enroll ? '请确认博雅选课' : '请确认续借'));
        expect(find.text('仅本次'), findsNothing);
        expect(server.enrollAttempts + server.renewAttempts, 0);
        if (enroll) {
          expect(find.textContaining('图论与城市交通'), findsWidgets);
          expect(find.text('课表 · 完整'), findsNothing);
        } else {
          expect(
            find.textContaining('拓扑学导论\n应还 ${d.school.day(2)}'),
            findsOneWidget,
          );
          expect(d.school.catalogReads, 0);
        }
        await d.tap(find.text(enroll ? '确认办理' : '确认续借'));
        if (enroll) {
          // 首页也会读取课表。以本轮的首次询权与卡片区分助手发起的查询。
          await d.wait(find.text('允许使用课表与考试？'));
          expect(server.enrollAttempts, 1);
          expect(find.text('本机办理结果'), findsOneWidget);
          expect(find.text('课表 · 完整'), findsNothing);
          await d.tap(find.text('仅本次'));
        }
      },
    );
    scenario.checkRelay(null);
    expect(server.enrollAttempts, enroll ? 1 : 0);
    expect(server.renewAttempts, enroll ? 0 : 1);
    if (enroll) {
      expect(endpoints, contains(TaskEndpoint.schedule));
      expect(find.text('本机办理结果'), findsOneWidget);
      expect(find.text('课表 · 完整'), findsOneWidget);
    } else {
      expect(d.school.postRenewReads, greaterThan(0));
      expect(d.school.catalogReads, 0);
      expect(find.text('结果待核对，请勿重复提交。'), findsOneWidget);
      expect(find.byTooltip('重新提问'), findsNothing);
    }
  }

  Future<void> branch() async {
    final present = scenario.name == 'branch-present-ui';
    d.school.compareElectives = present;
    final server = d.stack.server;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.textContaining('本页显示条数和读取状态'));
        expect(find.text('始终允许'), findsNothing);
        expect(server.enrollAttempts, 0);
        await d.tap(find.text('仅本次'));
        if (!present) {
          await d.wait(find.text('请确认博雅选课'));
          expect(server.enrollAttempts, 0);
          expect(endpoints.contains(TaskEndpoint.loans), isFalse);
          await d.tap(find.text('确认办理'));
        }
      },
    );
    scenario.checkRelay(null);
    expect(server.enrollAttempts, present ? 0 : 1);
    expect(endpoints.contains(TaskEndpoint.loans), !present);
    expect(find.text(present ? '课表 · 完整' : '当前借阅 · 完整'), findsOneWidget);
    if (!present) expect(find.text('本机办理结果'), findsOneWidget);
    final conversations = await d.tester.runAsync(d.assistant.conversations);
    expect(conversations!.single.title, '本次分析');
  }

  Future<void> schedule() async {
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    Future<void> send(String prompt, String action) async {
      await d.ask(
        prompt,
        afterSend: () async {
          await d.wait(find.text('确认$action日程？'));
          final button = find.widgetWithText(FilledButton, '确认$action');
          await d.tap(
            button.evaluate().isEmpty
                ? find.widgetWithText(FilledButton, '仍然$action')
                : button,
          );
        },
      );
    }

    await send(scenario.question, '创建');
    final first = (await d.agenda()).single;
    expect(first.content.title, '项目分工');
    expect(first.content.location, '丁楼');
    await send('往后挪一刻钟', '修改');
    final moved = (await d.agenda()).single;
    expect(moved.itemId, first.itemId);
    expect(
      DateTime.parse(moved.content.start!.rfc3339)
          .difference(DateTime.parse(first.content.start!.rfc3339)),
      const Duration(minutes: 15),
    );
    await send('还是取消了吧', '删除');
    expect(await d.agenda(), isEmpty);
    scenario.checkRelay(null);
  }

  Future<void> notice() async {
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.wait(find.byTooltip('发送'));
    await d.tap(find.byTooltip('更多操作'));
    await d.tap(find.text('从通知导入'));
    await d.tester.enterText(
      find.byType(TextFormField).last,
      scenario.question,
    );
    await d.tester.pump();
    await d.tap(find.text('提取并核对'));
    await d.wait(find.text('确认创建日程？'));
    expect(await d.agenda(), isEmpty);
    await d.tap(find.widgetWithText(FilledButton, '确认创建'));
    await d.wait(find.textContaining('日程回执'));
    expect((await d.agenda()).single.content.title, '项目分工');
    scenario.checkRelay(null);
  }

  Future<void> study() async {
    final pick = scenario.name == 'study-pick-ui';
    final count = pick ? 1 : 2;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    Future<void> review() async {
      await d.wait(find.text('请确认添加 $count 项复习日程'));
      expect(await d.agenda(), isEmpty);
      await d.tap(find.text('确认办理'));
    }

    if (pick) {
      await d.ask(scenario.question);
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
      await d.tap(find.byType(CheckboxListTile).last);
      await d.tap(find.text('加入日程（1）'));
      await d.wait(find.text('确认创建日程？'));
      expect(await d.agenda(), isEmpty);
      await d.tap(find.widgetWithText(FilledButton, '确认创建'));
      await d.wait(find.textContaining('日程回执'));
    } else {
      await d.ask(scenario.question, afterSend: review);
    }
    final created = await d.agenda();
    expect(created, hasLength(count));
    expect(created.map((e) => e.itemId).toSet(), hasLength(count));
    for (final (i, e) in created.indexed) {
      final start = DateTime.parse(e.content.start!.rfc3339)
          .toUtc()
          .add(const Duration(hours: 8));
      final end = DateTime.parse(e.content.end!.rfc3339)
          .toUtc()
          .add(const Duration(hours: 8));
      expect(
        start.toIso8601String().substring(0, 10),
        d.school.day(pick ? 3 : i + 2),
      );
      expect(end.difference(start), const Duration(hours: 1));
      expect(start.hour, greaterThanOrEqualTo(9));
      expect(end.hour * 60 + end.minute, lessThanOrEqualTo(1080));
    }
    expect(d.school.seen, containsAll(['课表', '考试']));
    scenario.checkRelay(null);
  }

  Future<void> boyaInChat() async {
    final accept = scenario.name == 'boya-ui';
    final server = d.stack.server;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.tap(find.text(accept ? '始终允许' : '仅本次'));
      },
    );
    expect(find.textContaining('图论与城市交通'), findsWidgets);
    expect(server.enrollAttempts, 0);
    await d.ask(
      '那就帮忙报上图论与城市交通这门吧',
      afterSend: () async {
        await d.wait(find.text('请确认博雅选课'));
        expect(server.enrollAttempts, 0);
        expect(find.textContaining('图论与城市交通'), findsWidgets);
        await d.tap(find.text(accept ? '确认办理' : '不办理'));
      },
    );
    expect(server.enrollAttempts, accept ? 1 : 0);
    expect(find.text('本机办理结果'), findsOneWidget);
    if (accept) {
      final chosen = await d.tester.runAsync(() async {
        final reader = await student(server);
        final fresh = await reader.fetchCoreSlot(
          CoreSlotId.bykcChosen,
          forceRefresh: true,
        ) as FeatureResult;
        return fresh.details
            .map((e) => e.presentation)
            .whereType<BykcChosenPresentation>()
            .singleOrNull;
      });
      expect(chosen?.courseId, 42);
      expect(chosen?.courseName, '图论与城市交通');
      final question = find.text('那就帮忙报上图论与城市交通这门吧');
      expect(question, findsOneWidget);
      final line = find
          .ancestor(of: question, matching: find.byType(Row))
          .first;
      expect(
        find.descendant(of: line, matching: find.byTooltip('重新提问')),
        findsNothing,
      );
    }
    scenario.checkRelay(null);
  }

  Future<void> bookInChat() async {
    final server = d.stack.server;
    final missing = scenario.name == 'book-no-id-ui';
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.tap(find.widgetWithText(FilledButton, '确认预约'));
        await d.wait(find.text('学术研讨类'));
        for (final field in {
          '联系电话': '010-00000000',
          '预约主题': '图论研讨',
          '活动内容': '讨论课堂练习',
          '参与人说明': '合成同学',
        }.entries) {
          final input = find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == field.key,
          );
          await d.tester.ensureVisible(input);
          await d.tester.enterText(input, field.value);
          await d.tester.pump();
        }
        expect(server.roomSubmitCount, 0);
        await d.tap(find.text('提交预约'));
        if (!missing) {
          await d.wait(find.text('请确认创建待办'));
          expect(server.roomSubmitCount, 1);
          expect(await d.agenda(), isEmpty);
          expect(find.textContaining('13:40'), findsWidgets);
          await d.tap(find.widgetWithText(FilledButton, '确认创建待办'));
        }
      },
    );
    expect(server.roomSubmitCount, 1);
    expect(find.byTooltip('重新提问'), findsNothing);
    final actual = await d.agenda();
    if (missing) {
      expect(endpoints.contains(TaskEndpoint.detail), isFalse);
      expect(find.text('未取得本次订单编号，请在我的预约中核对。'), findsOneWidget);
      expect(find.textContaining('14:10'), findsWidgets);
      expect(find.textContaining('预约回执 · 已核实预约成立'), findsNothing);
      expect(actual, isEmpty);
    } else {
      expect(endpoints.where((e) => e == TaskEndpoint.detail), hasLength(1));
      expect(find.text('预约回执 · 已核实预约成立'), findsOneWidget);
      final todo = actual.single.content;
      expect(todo.title, '准备讨论材料');
      expect(
        DateTime.parse(todo.due!.rfc3339).toUtc(),
        DateTime.parse('${d.school.day(1)}T13:40:00+08:00'),
      );
      await d.ask(
        '刚才加的待办再往后推十分钟，预约别动。',
        afterSend: () async {
          await d.wait(find.text('确认修改待办？'));
          expect(find.textContaining('13:50'), findsWidgets);
          await d.tap(find.widgetWithText(FilledButton, '确认修改'));
        },
      );
      final moved = (await d.agenda()).single;
      expect(moved.itemId, actual.single.itemId);
      expect(
        DateTime.parse(moved.content.due!.rfc3339).toUtc(),
        DateTime.parse('${d.school.day(1)}T13:50:00+08:00'),
      );
      expect(server.roomSubmitCount, 1);
    }
    scenario.checkRelay(null);
  }

  Future<void> solveLogin(int expectedWrites) async {
    final tester = d.tester;
    final password = find.byWidgetPredicate(
      (w) => w is TextField && w.obscureText,
    );
    await d.wait(password);
    await tester.enterText(password, 'fixture-password');
    await d.tap(find.widgetWithText(FilledButton, '登录'));
    final code = find.byKey(const ValueKey('captcha-answer-direct'));
    await d.wait(code);
    expect(campus.images, greaterThan(0));
    expect(campus.answers, 0);
    expect(d.stack.server.renewAttempts, expectedWrites);
    await tester.enterText(code, 'a2b3c4');
    await d.tap(find.byKey(const ValueKey('captcha-submit')));
  }

  Future<void> authorizeInChat() async {
    final always = scenario.name == 'read-always-ui';
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('允许使用图书借阅？'));
        expect(endpoints.contains(TaskEndpoint.loans), isFalse);
        await d.tap(find.text(always ? '始终允许' : '仅本次'));
      },
    );
    expect(find.text('当前借阅 · 完整'), findsOneWidget);
    expect(d.stack.server.renewAttempts, 0);
    final service = d.assistant;
    final profile = (await d.tester.runAsync(service.profiles))!.single;
    expect(profile.allows(AiDataCategory.loans), always);
    final conversation = (await d.tester.runAsync(service.conversations))!
        .single;
    final preview = (await d.tester.runAsync(
      () => service.messages(conversation.id),
    ))!;
    if (always) {
      expect(preview.messages.first.text, scenario.question);
      expect(
        preview.messages.last.cards.map((card) => card.kind),
        contains(AiHistoryCardKind.loans),
      );
    } else {
      expect(conversation.title, '本次分析');
      expect(preview.messages.map((m) => m.text), ['本次分析', '已结束本次分析，未保留明细。']);
      expect(preview.messages.expand((m) => m.cards), isEmpty);
    }
    scenario.checkRelay(null);
  }

  Future<void> loginInChat() async {
    final tester = d.tester;
    final server = d.stack.server;
    final afterWrite = scenario.name == 'renew-reauth-ui';
    final expectedWrites = afterWrite ? 1 : 0;
    final prior = (await tester.runAsync(d.stack.localAccountStore.read))!;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    campus.challengeAfterRenewal = afterWrite;
    campus.needsLogin = !afterWrite;
    await d.ask(
      scenario.question,
      afterSend: () async {
        if (afterWrite) {
          await d.tap(find.widgetWithText(FilledButton, '确认续借'));
        }
        await d.wait(find.text('需要重新登录'));
        expect(
          find.text(afterWrite ? '登录后只核对已经提交的操作。' : '登录后将重新核实本轮条件。'),
          findsOneWidget,
        );
        expect(server.renewAttempts, expectedWrites);
        await d.tap(find.widgetWithText(FilledButton, '重新登录'));
        await solveLogin(expectedWrites);
        await d.wait(find.text('本轮未保存到历史，请保留需要的结果。'));
      },
    );
    final after = (await tester.runAsync(d.stack.localAccountStore.read))!;
    expect(after.generation, greaterThan(prior.generation));
    expect(after.account!.id == prior.account!.id, isTrue);
    expect(campus.answers, 1);
    expect(server.renewAttempts, expectedWrites);
    expect(
      find.text(afterWrite ? '续借回执 · 已核实续借生效' : '课表 · 完整'),
      findsOneWidget,
    );
    expect(find.text('确认续借'), findsNothing);
    expect(d.saved, isFalse);
    scenario.checkRelay(null);
  }

  /// 从正式聊天页发起，恢复历史后只刷新借阅列表，不再次执行续借。
  Future<void> renewInChat() async {
    final tester = d.tester;
    final server = d.stack.server;
    await d.tap(find.byTooltip('打开 UBAA 助手'));
    await d.ask(
      scenario.question,
      afterSend: () async {
        await d.wait(find.text('请确认续借'));
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('当前借阅 · 完整'), findsOneWidget);
        expect(
          find.textContaining('拓扑学导论\n应还 ${d.school.day(2)}'),
          findsOneWidget,
        );
        expect(server.renewAttempts, 0);
        await d.tap(find.widgetWithText(FilledButton, '确认续借'));
      },
    );
    expect(d.saved, isTrue);
    expect(d.savedAnswer == '已核实续借生效。', isTrue);
    expect(server.renewAttempts, 1);
    expect(find.text('续借回执 · 已核实续借生效'), findsOneWidget);
    expect(find.text('应还日：${d.school.day(16)}'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    final conversation = (await tester.runAsync(d.assistant.conversations))!
        .single;
    final history = (await tester.runAsync(
      () => d.assistant.messages(conversation.id),
    ))!;
    final cards = history.messages.last.cards;
    expect(
      cards.map((c) => c.kind),
      unorderedEquals([
        AiHistoryCardKind.exams,
        AiHistoryCardKind.loans,
        AiHistoryCardKind.renewed,
      ]),
    );
    expect(
      cards.expand((c) => c.rows).every((row) => row.reference == null),
      isTrue,
    );
    expect(
      cards
          .singleWhere((c) => c.kind == AiHistoryCardKind.loans)
          .rows
          .single
          .date,
      d.school.day(2),
    );
    expect(
      cards
          .singleWhere((c) => c.kind == AiHistoryCardKind.renewed)
          .rows
          .single
          .date,
      d.school.day(16),
    );
    await d.fresh();
    await d.tap(find.byTooltip('历史对话'));
    await d.tap(find.widgetWithText(ListTile, conversation.title));
    await d.wait(find.text('历史记录 · 续借回执'));
    expect(find.byTooltip('复制提问'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    expect(find.text('确认续借'), findsNothing);
    final loans = find.ancestor(
      of: find.text('历史记录 · 当前借阅'),
      matching: find.byType(Card),
    );
    expect(
      find.descendant(of: loans, matching: find.text('去原页查看')),
      findsOneWidget,
    );
    campus.calls.clear();
    await d.tap(find.descendant(of: loans, matching: find.text('刷新')));
    await d.wait(find.text('刷新结果 · 当前借阅'));
    expect(
      find.textContaining('应还 ${d.school.day(16)} · 剩余续借 1 次'),
      findsOneWidget,
    );
    expect(endpoints.where((e) => e == TaskEndpoint.loans), hasLength(1));
    expect(server.renewAttempts, 1);
    expect(server.roomSubmitCount, 0);
    expect(await d.agenda(), isEmpty);
    final after = (await tester.runAsync(
      () => d.assistant.messages(conversation.id),
    ))!;
    expect(after.revision, history.revision);
    scenario.checkRelay(null);
  }
}
