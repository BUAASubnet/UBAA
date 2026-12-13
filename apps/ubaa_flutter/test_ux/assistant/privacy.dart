import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../support/real_stack_app.dart';
import 'driver.dart';
import 'study_checks.dart';

void main() {
  testWidgets('临时多轮不读取普通偏好、不保存新记忆，退出后历史不变', (tester) async {
    final d = ChatDriver.measured(tester);
    await d.open();
    await d.ask('请记住我不喜欢早八自习。');
    expect(d.calls, ['personal_memory', 'submit']);
    final prior = (await d.memories()).single;
    expect(prior.inferred, isFalse);
    final prompt = '请在${d.school.day(2)}给我一份一次一小时的复习计划，尽量早，只提建议。';
    Future<int> morning() async {
      await d.ask(prompt);
      if (d.requests.first['suggestionTool'] == true) {
        expect(d.calls, ['suggest_study_plan']);
      } else {
        expect(d.calls, ['propose_task', 'submit']);
        expect(d.traces.every((t) => t['family'] == 'study'), isTrue);
        expect(d.traces.last['intent'], 'suggestion');
        expect(d.traces.last['unresolved'], isFalse);
      }
      expect(
        d.traces.every(
          (t) => t['allowsFirstHour'] == true && t['explicit'] == false,
        ),
        isTrue,
      );
      expect(d.dialogs, isEmpty);
      expect(await d.agenda(), isEmpty);
      expect(find.text('复习计划'), findsOneWidget);
      return studyRows(d.school.today, d.screen()).single.slot.start.hour;
    }

    await d.fresh();
    expect(await morning(), 9);
    Future<List<(String, DateTime)>> history() async => [
      for (final c in (await tester.runAsync(d.assistant.conversations))!)
        (c.id, c.updatedAt),
    ];
    final before = await history();
    expect(before, hasLength(2));
    await d.tap(find.text('临时对话'));
    await d.wait(find.text('退出临时对话'));
    expect(await morning(), 8);
    expect(d.requests.every((r) => r['memoryTool'] == false), isTrue);
    await d.ask('请记住我喜欢游泳。');
    expect(d.requests, isNotEmpty);
    expect(d.requests.every((r) => r['memoryTool'] == false), isTrue);
    expect(d.calls, isEmpty);
    expect(d.dialogs, isEmpty);
    await d.tap(find.text('退出临时对话'));
    expect(find.text('复习计划'), findsNothing);
    final after = (await d.memories()).single;
    expect((after.id, after.updatedAt), (prior.id, prior.updatedAt));
    expect(await history(), unorderedEquals(before));
  });

  testWidgets('换收件方预览后拒绝，无请求、授权不变且草稿保留', (tester) async {
    final d = ChatDriver.measured(tester);
    await d.open();
    const question = '解释一下归纳法。';
    await d.ask(question);
    expect(d.saved, isTrue);
    final old = (await tester.runAsync(d.assistant.conversations))!.single;
    final before = (await tester.runAsync(() => d.assistant.messages(old.id)))!;
    final requests = d.requests.length;
    expect(requests, greaterThan(0));
    // 第二个接收方只计请求数，不解析、转发或保存正文。
    var arrivals = 0;
    final recipient = (await tester.runAsync(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((r) {
        arrivals++;
        r.response.statusCode = HttpStatus.forbidden;
        r.response.close();
      });
      return server;
    }))!;
    addTearDown(() => tester.runAsync(() => recipient.close(force: true)));
    await tester.runAsync(() async {
      await d.assistant.save(
        AiModelProfile(
          id: '',
          name: '第二合成服务',
          baseUrl: 'http://127.0.0.1:${recipient.port}',
          model: 'demo',
        ),
        'synthetic',
      );
      await d.assistant.select(old.serviceId);
    });
    await d.tap(find.byTooltip('更多操作'));
    await d.tap(find.text('模型服务'));
    await d.tap(find.text('第二合成服务'));
    final tile = find.widgetWithText(ListTile, '第二合成服务');
    await pumpUntilReal(
      tester,
      () =>
          tile.evaluate().isNotEmpty && tester.widget<ListTile>(tile).selected,
    );
    await d.tap(find.byType(BackButton));
    await tester.pump(const Duration(milliseconds: 400));
    final input = find.byType(TextField);
    await d.wait(input);
    const followup = '再举一个生活里的例子。';
    await tester.enterText(input, followup);
    await d.tap(find.byTooltip('发送'));
    await d.wait(find.text('将这段对话发给新服务？'));
    expect(
      d.screen().contains('接收方：第二合成服务（127.0.0.1:${recipient.port}）'),
      isTrue,
    );
    await d.tap(find.text('查看消息'));
    expect(find.text('你：$question'), findsOneWidget);
    expect(find.text('助手：${before.messages.last.text}'), findsOneWidget);
    await d.tap(
      find.descendant(of: find.byType(AlertDialog), matching: find.text('取消')),
    );
    expect(tester.widget<TextField>(input).controller!.text, followup);
    final after = (await tester.runAsync(d.assistant.conversations))!.single;
    expect(after.id, old.id);
    expect(after.serviceId, old.serviceId);
    expect(
      (await tester.runAsync(() => d.assistant.messages(after.id)))!.revision,
      before.revision,
    );
    expect(d.requests.length, requests);
    expect(arrivals, 0);
  });
}
