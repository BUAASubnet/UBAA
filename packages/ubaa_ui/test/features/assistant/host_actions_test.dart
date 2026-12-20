import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ui/src/app/navigation/shell_inputs.dart';
import 'package:ubaa_ui/src/features/assistant/assistant_shell.dart';
import 'package:ubaa_ui/src/features/assistant/chat_business.dart';
import 'package:ubaa_ui/src/features/assistant/host_actions.dart';
import 'package:ubaa_ui/src/features/ygdk/access.dart';
import 'package:ubaa_ui/src/theme.dart';

void main() {
  testWidgets('页面与主题使用主界面回调，确认前换号不会修改设置', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);
    final themes = <ThemeMode>[];
    final pages = <String>[];
    var current = true;
    final shell = AssistantShell(
      current: () => current,
      utility: pages.add,
      app: ShellAppInputs(
        appearance: UiAppearanceSettings(onThemeModeChanged: themes.add),
      ),
    );
    final host = AssistantActions(
      tester.element(find.byType(Scaffold)),
      generation,
      shell,
      () async => current,
      () => current,
      navigate: (link) => link.open(),
      localPage: (_) => null,
    );
    final page = await host.openPage('profile');
    expect(pages, isEmpty);
    await page!.run();
    expect(pages, ['我的资料']);
    expect(await host.updateSetting('theme', 'beijing'), isNull);
    final dark = await host.updateSetting('theme', 'dark');
    expect(themes, isEmpty);
    await dark!.run();
    final light = await host.updateSetting('theme', 'light');
    current = false;
    expect(await light!.run(), isNull);
    expect(themes, [ThemeMode.dark]);
  });

  testWidgets('无选图回调时仍开放阳光打卡表单入口', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);
    final interaction = businessInteraction(
      tester.element(find.byType(Scaffold)),
      generation,
      () => true,
      sport: const YgdkDetailAccess(),
    );
    expect(interaction.sport, isNotNull);
  });
}
