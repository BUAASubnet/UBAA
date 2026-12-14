import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../support/real_stack_app.dart';
import '../support/sim_campus_server.dart';

class ChatDriver {
  ChatDriver(this.tester)
    : metrics = Platform.environment['UBAA_SCENARIO_METRICS'];
  final WidgetTester tester;
  late final CampusFixtures school;
  late final RealStackTestEnv stack;
  late final AiService assistant;
  late final String account;
  final turns = <String>[];
  bool saved = false;
  String? savedAnswer;
  final String? metrics;
  int number = 0;
  bool get live => metrics != null;
  List<AiHistoryCard> savedCards = const [];
  Iterable<CheckboxListTile> get draftSlots =>
      tester.widgetList<CheckboxListTile>(find.byType(CheckboxListTile));
  bool has(String text) => find.text(text).evaluate().isNotEmpty;
  Future<void> wait(Finder finder) => pumpUntilReal(
    tester,
    () => finder.evaluate().isNotEmpty,
    timeout: live ? const Duration(seconds: 45) : const Duration(seconds: 15),
  );
  Future<void> tap(Finder finder) async {
    await wait(finder);
    await tester.ensureVisible(finder.last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(finder.last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> startHost({
    void Function(CampusFixtures)? prepareSchool,
    String gateway = 'campus',
    BhpanFilePicker picker = const SystemBhpanFilePicker(),
  }) async {
    tester.view.physicalSize = const Size(980, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    stack = (await tester.runAsync(
      () => RealStackTestEnv.create(gatewayState: gateway),
    ))!;
    school = stack.server.useSchool(
      Directory('${stack.configDir.path}/school'),
    );
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });
    prepareSchool?.call(school);
    await tester.pumpWidget(stack.buildHost(bhpanFilePicker: picker));
    await pumpUntilReal(
      tester,
      () => find.byType(TextField).evaluate().length >= 2,
    );
    await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tap(find.widgetWithText(FilledButton, '登录'));
    await wait(find.byType(AssistantControls));
    final controls = tester.widget<AssistantControls>(
      find.byType(AssistantControls),
    );
    await tester.runAsync(() => controls.setEnabled(true));
    await wait(find.byTooltip('打开 UBAA 助手'));
    await wait(find.textContaining('组合数学'));
    await stack.settleMaterials(tester);
    assistant = tester
        .widget<AssistantEntry>(find.byType(AssistantEntry))
        .service;
    await tester.runAsync(() async {
      account = (await stack.localAccountStore.read())!.account!.id;
    });
  }

  Future<void> open({
    bool fullAccess = false,
    BhpanFilePicker picker = const SystemBhpanFilePicker(),
  }) async {
    final port = int.parse(Platform.environment['UBAA_SCENARIO_PORT']!);
    await startHost(picker: picker);
    // 预置测试账号的模型服务、持续读取授权和记忆开关；业务只能由输入框触发。
    await tester.runAsync(() async {
      AiModelProfile profile(String id) => AiModelProfile(
        id: id,
        name: '合成服务',
        baseUrl: 'http://127.0.0.1:$port',
        model: 'demo',
        fullAccess: fullAccess,
        permissions: AiProfilePermissions(
          categories: const [
            AiDataCategory.calendar,
            AiDataCategory.agenda,
            AiDataCategory.assignments,
            AiDataCategory.venues,
            AiDataCategory.classrooms,
            AiDataCategory.boya,
          ],
        ),
      );
      await assistant.save(
        profile(''),
        Platform.environment['UBAA_SCENARIO_TOKEN']!,
      );
      await assistant.save(
        profile((await assistant.profiles()).single.id),
        null,
      );
      await assistant.memories.setEnabled(true);
    });
    await tap(find.byTooltip('打开 UBAA 助手'));
    await wait(find.byTooltip('发送'));
  }

  Future<bool> persisted() async => (await tester.runAsync(() async {
    // 同号原地重认证后，历史只从宿主当前账号服务读取。
    final current = tester
        .widget<AssistantEntry>(
          find.byType(AssistantEntry, skipOffstage: false),
        )
        .service;
    for (final row in await current.conversations()) {
      final history = (await current.messages(row.id)).messages;
      if (history.length >= 2) {
        final user = history[history.length - 2];
        if (user.fromUser &&
            user.text == turns.last &&
            !history.last.fromUser &&
            history.last.text.trim().isNotEmpty) {
          savedAnswer = history.last.text;
          savedCards = history.last.cards;
        }
      }
      if (history.length != turns.length * 2) continue;
      if (turns.indexed.every(
        (e) =>
            history[2 * e.$1].fromUser &&
            history[2 * e.$1].text == e.$2 &&
            !history[2 * e.$1 + 1].fromUser &&
            (e.$2 == '本次分析'
                ? history[2 * e.$1 + 1].text == '已结束本次分析，未保留明细。' &&
                      history[2 * e.$1 + 1].cards.isEmpty
                : history[2 * e.$1 + 1].text.trim().isNotEmpty),
      )) {
        return true;
      }
    }
    return false;
  }))!;

  Future<void> ask(
    String prompt, {
    bool once = false,
    bool holdout = false,
    Future<void> Function()? afterSend,
  }) async {
    savedAnswer = null;
    const hint = '输入消息';
    final input = find.byWidgetPredicate(
      (w) =>
          w is TextField && (w.decoration?.hintText?.startsWith(hint) ?? false),
    );
    await wait(input);
    await tester.enterText(input, prompt);
    await tester.pump();
    if (metrics case final folder?) {
      if (File('$folder/failed').existsSync()) fail('模型中继失败');
      final turn = File('$folder/turn');
      number = (turn.existsSync() ? int.parse(turn.readAsStringSync()) : 0) + 1;
      turn.writeAsStringSync('$number');
      debugPrint('验收：轮次 $number');
    }
    final sent = DateTime.now().millisecondsSinceEpoch;
    await tap(find.byTooltip('发送'));
    turns.add(once ? '本次分析' : prompt);
    await afterSend?.call();
    final deadline = DateTime.now().add(const Duration(seconds: 140));
    while (find.byTooltip('停止生成').evaluate().isNotEmpty) {
      if (DateTime.now().isAfter(deadline)) fail('本轮生成未结束');
      if (holdout && has('不允许')) {
        await tap(find.text('不允许'));
        debugPrint('验收：轮次 $number 拒绝额外授权');
      } else if (holdout && has('不办理')) {
        await tap(find.text('不办理'));
        fail('仅要求建议时出现办理确认');
      } else if (has('仅本次') || has('不办理')) {
        fail('出现预期之外的交互');
      } else {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    await tester.pump(const Duration(milliseconds: 200));
    await stack.settleMaterials(tester);
    saved = await persisted();
    final finished = DateTime.now().millisecondsSinceEpoch;
    debugPrint('验收：轮次 $number 结束=$finished 保存=$saved');
    debugPrint('验收：轮次 $number 发出=$sent');
  }
}
