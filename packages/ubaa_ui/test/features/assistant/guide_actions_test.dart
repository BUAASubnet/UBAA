import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/guide_actions.dart';
import 'package:ubaa_ui/src/features/assistant/guide_knowledge.dart';
import 'package:ubaa_ui/src/features/assistant/guide_shell.dart';
import 'package:ubaa_ui/src/app/navigation/shell_inputs.dart';
import 'package:ubaa_ui/src/theme.dart';

AiGuidePlan _plan(AiGuideCommand command, {int? section}) =>
    AiGuidePlan(command: command, section: section);
void main() {
  test('服务知识覆盖借阅、成绩、财务、评教、空教室、打印与提醒', () {
    final text = publicGuideTopics
        .map((topic) => guideReference(_plan(topic)).rows.single.timing)
        .join();
    for (final expected in [
      '应还日期',
      '部分统计',
      '到账以银行',
      '停止提交',
      '教室开放',
      '设备登录取件',
      '首页提醒',
    ]) {
      expect(text, contains(expected));
    }
  });
  test('公开作息与应用说明引用原文，超出依据不答', () {
    final answer = guideReference(_plan(AiGuideCommand.bellTimes, section: 3));
    expect(answer.rows.single.timing, contains('09:50'));
    expect(answer.range, contains('2026—2027'));
    expect(answer.coverage.join(), contains('校历'));
    expect(
      guideReference(_plan(AiGuideCommand.bellTimes, section: 15)).unknown,
      isTrue,
    );
    expect(guideReference(_plan(AiGuideCommand.publicCampus)).unknown, isTrue);
    for (final query in AiGuideCommand.values.where(
      (c) => c.kind == AiGuideKind.query && c != AiGuideCommand.publicCampus,
    )) {
      final card = guideReference(_plan(query));
      expect(card.coverage.join(), contains('来源'));
      expect(card.range, isNotEmpty);
      expect(card.rows, isNotEmpty);
    }
  });
  testWidgets('逐条只确认一次，全权不手选，权限变化时旧任务失效', (tester) async {
    final changes = <ThemeMode>[];
    var current = true;
    final shell = GuideShell(
      current: () => current,
      app: ShellAppInputs(
        appearance: UiAppearanceSettings(onThemeModeChanged: changes.add),
      ),
    );
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (c) {
            context = c;
            return const Scaffold();
          },
        ),
      ),
    );
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);
    final phases = <AiPhase>[];
    Future<AiToolCard?> run(
      bool full, [
      AiGuideCommand command = AiGuideCommand.dark,
    ]) => guideInteraction(
      context,
      generation,
      GuideSession(
        shell: () => shell,
        full: full,
        onPhase: phases.add,
        current: () async => current,
        navigate: (_) => fail('不可导航'),
      ),
    )(_plan(command), () async => current);
    final unavailable = await run(true, AiGuideCommand.exportAgenda);
    expect(unavailable?.unknown, isTrue);
    expect(phases, isEmpty);
    final pending = run(false);
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(find.textContaining('深色模式'), findsWidgets);
    await tester.tap(find.text('确认执行'));
    await tester.pumpAndSettle();
    expect(await pending, isNotNull);
    expect(phases, [AiPhase.confirmation]);
    expect(changes, [ThemeMode.dark]);
    await run(true);
    expect(changes, hasLength(2));
    final old = run(false);
    await tester.pumpAndSettle();
    current = false;
    await tester.tap(find.text('确认执行'));
    await tester.pumpAndSettle();
    await old;
    expect(changes, hasLength(2));
  });
}
