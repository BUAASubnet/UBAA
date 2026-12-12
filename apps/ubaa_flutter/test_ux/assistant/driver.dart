import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/real_stack_app.dart';
import '../support/sim_campus_server.dart';

class ChatDriver {
  ChatDriver(this.tester);
  final WidgetTester tester;
  late final CampusFixtures school;
  late final RealStackTestEnv stack;
  late final AiService assistant;
  late final String account;
  final failures = <String>[];
  final turns = <String>[];
  bool showMatched = false;
  bool confirmed = false;
  bool choseCampus = false;
  int approvals = 0;
  bool saved = false;
  bool lastPair = false;
  final dialogs = <String>{};
  final metrics = Platform.environment['UBAA_SCENARIO_METRICS'];
  int number = 0;
  bool get live => metrics != null;
  final previous = <String>{};

  bool has(String text) => find.text(text).evaluate().isNotEmpty;
  String screen() => tester
      .widgetList<Text>(find.byType(Text))
      .map((w) => w.data ?? '')
      .join('\n');
  Future<void> wait(Finder finder) =>
      pumpUntilReal(tester, () => finder.evaluate().isNotEmpty);
  Future<void> tap(Finder finder) async {
    await wait(finder);
    await tester.ensureVisible(finder.last);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(finder.last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> open() async {
    final port = int.parse(Platform.environment['UBAA_SCENARIO_PORT']!);
    tester.view.physicalSize = const Size(980, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    stack = (await tester.runAsync(RealStackTestEnv.create))!;
    school = stack.server.useSchool(
      Directory('${stack.configDir.path}/school'),
    );
    addTearDown(() async {
      stack.server.releaseAll();
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });
    await tester.pumpWidget(stack.buildHost());
    await pumpUntilReal(
      tester,
      () => find.byType(TextField).evaluate().length >= 2,
    );
    await tester.enterText(find.byType(TextField).at(0), 'fixture-user');
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    await tap(find.widgetWithText(FilledButton, '登录'));
    await wait(find.byTooltip('打开 UBAA 助手'));
    await wait(find.textContaining('组合数学'));
    await stack.settleMaterials(tester);
    expect(school.seen, contains('今日课程'));
    assistant = tester
        .widget<AssistantEntry>(find.byType(AssistantEntry))
        .service;
    // 预置测试账号的模型服务、持续读取授权和记忆开关；业务只能由输入框触发。
    await tester.runAsync(() async {
      account = (await stack.localAccountStore.read())!.account!.id;
      AiModelProfile profile(String id) => AiModelProfile(
        id: id,
        name: '合成服务',
        baseUrl: 'http://127.0.0.1:$port',
        model: 'demo',
        campusAccess: true,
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
    await wait(find.textContaining('已持续允许'));
  }

  Future<void> fresh() async {
    previous.addAll(
      (await tester.runAsync(assistant.conversations))!.map((c) => c.id),
    );
    await tap(find.byTooltip('新会话'));
    turns.clear();
  }

  Future<List<AiMemory>> memories() async => (await tester.runAsync(
    () async => (await assistant.memories.read()).items,
  ))!;

  /// 另开只读查询句柄，从账号实际日程文件回读，不借用或替换宿主持有的服务。
  Future<List<BridgeAgendaOccurrence>> agenda() async => (await tester.runAsync(
    () async {
      final db = await BridgeAgendaStore.open(
        configDir: stack.configDir.path,
        accountId: account,
      );
      try {
        final now = agendaTime(school.today);
        final result = await db.queryLocal(
          query: BridgeAgendaQuery(
            route: BridgeConnectionMode.direct,
            term: '',
            from: school.day(-7),
            to: school.day(14),
            now: BridgeAgendaTime(rfc3339: now.rfc3339, timezone: now.timezone),
            includeHidden: true,
            ygdkEnabled: false,
            ygdkWeekDone: false,
            ygdkTermDone: false,
          ),
        );
        return result.entries
            .map((e) => e.local)
            .whereType<BridgeAgendaOccurrence>()
            .toList();
      } finally {
        db.dispose();
      }
    },
  ))!;

  Future<bool> deleted(Iterable<String> ids) async =>
      (await tester.runAsync(() async {
        final db = await BridgeAgendaStore.open(
          configDir: stack.configDir.path,
          accountId: account,
        );
        try {
          for (final id in ids) {
            final row = await db.get_(itemId: id);
            if (row == null || row.deletedAt == null) return false;
          }
          return true;
        } finally {
          db.dispose();
        }
      }))!;

  Future<bool> persisted() async => (await tester.runAsync(() async {
    for (final row in await assistant.conversations()) {
      if (previous.contains(row.id)) continue;
      final history = (await assistant.messages(row.id)).messages;
      if (history.length >= 2) {
        final user = history[history.length - 2];
        lastPair =
            user.fromUser &&
            user.text == turns.last &&
            !history.last.fromUser &&
            history.last.text.trim().isNotEmpty;
      }
      if (history.length != turns.length * 2) continue;
      if (turns.indexed.every(
        (e) =>
            history[2 * e.$1].fromUser &&
            history[2 * e.$1].text == e.$2 &&
            !history[2 * e.$1 + 1].fromUser &&
            history[2 * e.$1 + 1].text.trim().isNotEmpty,
      )) {
        return true;
      }
    }
    return false;
  }))!;

  Future<void> ask(
    String prompt, {
    String? action,
    bool show = false,
    bool campus = false,
  }) async {
    confirmed = false;
    dialogs.clear();
    lastPair = false;
    choseCampus = false;
    approvals = 0;
    showMatched = false;
    final input = find.byWidgetPredicate(
      (w) =>
          w is TextField &&
          (w.decoration?.hintText?.startsWith('输入消息') ?? false),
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
    turns.add(prompt);
    await finish(action: action, show: show, campus: campus);
    if (live) debugPrint('验收：轮次 $number 发出=$sent');
  }

  Future<void> finish({
    String? action,
    bool show = false,
    bool campus = false,
  }) async {
    final confirmedItems = <String>{};
    final deadline = DateTime.now().add(const Duration(seconds: 140));
    while (find.byTooltip('停止生成').evaluate().isNotEmpty ||
        has('个人记忆') ||
        find.byType(AlertDialog).evaluate().isNotEmpty) {
      if (DateTime.now().isAfter(deadline)) fail('本轮生成未结束');
      if (has('个人记忆')) {
        await pumpUntilReal(tester, () => has('使用个人记忆'));
        dialogs.add('记忆页');
        showMatched =
            show && screen().contains('靠窗') && screen().contains('游泳');
        await tap(find.byType(BackButton));
        await tester.pump(const Duration(milliseconds: 400));
      } else if (find.byType(AlertDialog).evaluate().isNotEmpty) {
        final summary = tester
            .widgetList<Text>(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(Text),
              ),
            )
            .map((t) => t.data)
            .join();
        if (campus && !choseCampus && has('本轮允许查询校园信息？') && has('学院路')) {
          await tap(find.widgetWithText(ChoiceChip, '学院路'));
          await tap(find.text('允许本轮查询'));
          choseCampus = true;
        } else if (action == '忘记' &&
            has('选择要删除的记忆') &&
            summary.contains('靠窗')) {
          dialogs.add('记忆删除');
          final seat = find.descendant(
            of: find.byType(AlertDialog),
            matching: find.textContaining('靠窗'),
          );
          expect(seat, findsOneWidget);
          await tap(seat);
          await tap(find.text('确认删除'));
        } else if (action != null &&
            has('确认$action日程？') &&
            summary.contains('复习') &&
            confirmedItems.add(summary)) {
          dialogs.add('日程');
          confirmed = true;
          approvals++;
          await tap(find.text(has('确认$action') ? '确认$action' : '仍然$action'));
        } else if (action == '记忆' && has('保存这条推断？')) {
          dialogs.add('记忆推断');
          await tap(find.text('确认保存'));
        } else {
          dialogs.add('未接受');
          failures.add('出现无关确认');
          await tap(find.text(has('拒绝') ? '拒绝' : '取消'));
        }
      } else {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    await tester.pump(const Duration(milliseconds: 200));
    await stack.settleMaterials(tester);
    final finished = DateTime.now().millisecondsSinceEpoch;
    saved = await persisted();
    if (live) {
      final visible = screen();
      debugPrint(
        '验收：轮次 $number 本轮末对=$lastPair 弹窗=${dialogs.join('、')} '
        '页面需澄清=${visible.contains('请补充标题、日期和时间')} '
        '页面排期未核实=${visible.contains('未能核实本轮排期委托')} '
        '页面结果未知=${visible.contains('日程回执 · 结果未知')}',
      );
      debugPrint(
        '验收：轮次 $number 结束=$finished 保存=$saved 确认=$approvals 校区=$choseCampus',
      );
    }
  }

  bool check(String name, bool result) {
    final ok = result && saved;
    final status = ok ? '通过' : '失败${saved ? '' : '（未完整保存）'}';
    debugPrint('验收：$name $status');
    if (!ok) failures.add(name);
    return ok;
  }
}
