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
  testWidgets('每项操作只确认一次，缺少确认或等待期间权限变化不执行', (tester) async {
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
      AiGuideCommand command, {
      Future<bool> Function(String)? confirm,
    }) => guideInteraction(
      context,
      generation,
      GuideSession(
        shell: () => shell,
        onPhase: phases.add,
        current: () async => current,
        navigate: (_) => fail('不可导航'),
      ),
    )(AiGuidePlan(command: command, confirm: confirm), () async => current);
    expect((await run(AiGuideCommand.exportAgenda))?.unknown, isTrue);
    expect(phases, isEmpty);
    await run(AiGuideCommand.dark);
    expect(changes, isEmpty);
    phases.clear();
    await run(
      AiGuideCommand.dark,
      confirm: (impact) async {
        expect(impact, contains('外观'));
        return true;
      },
    );
    expect(phases, [AiPhase.confirmation]);
    expect(changes, [ThemeMode.dark]);
    await run(
      AiGuideCommand.dark,
      confirm: (_) async {
        current = false;
        return true;
      },
    );
    expect(changes, [ThemeMode.dark]);
  });
}
