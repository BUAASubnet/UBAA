import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/features/assistant/settings.dart';
import 'package:ubaa_ui/src/theme.dart';

import 'chat/harness.dart';

part 'history_cases.dart';
part 'experience_cases.dart';
part 'campus_cases.dart';
part 'agenda_cases.dart';
part 'guide_cases.dart';

typedef _Service = ChatTestService;
const _one = primaryProfile;
const _two = secondaryProfile;
const _ask = askChat;
const _reply = replyToChat;
const _press = pressChatButton;
const _tapText = tapChatText;
const _item = chatItem;

Future<void> _mount(WidgetTester tester, _Service service) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiChatPage(service: service),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  _experienceTests();
  testWidgets('含凭据的问题在创建标题及发送前停止，保留可修改草稿', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    const input = '这段话足够长，凭据在标题截断位置之后也必须拦住。演示凭据值';
    await _ask(tester, input);
    await tester.pump();
    expect(service.created, isEmpty);
    expect(service.prompts, isEmpty);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      input,
    );
    expect(find.textContaining('移除密钥'), findsOneWidget);
  });
  testWidgets('历史消息不能重提，本次普通提问只回填草稿', (tester) async {
    final service = _Service()..history.add(_item('old', '借阅'));
    service.records['old'] = const [
      AiMessage(text: '续借图书', fromUser: true),
      AiMessage(text: '旧回答', fromUser: false),
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '借阅');
    expect(find.byTooltip('重新提问'), findsNothing);
    await _ask(tester, '查课表');
    await _reply(tester, service, '普通回答');
    await _press(tester, '重新提问');
    expect(service.prompts, ['查课表']);
    await _press(tester, '发送');
    expect(service.lastTools!.readOnly, isFalse);
    expect(service.lastTools!.onBusiness, isNotNull);
    expect(service.ids, ['old', 'old']);
    await _reply(tester, service, '普通回答');
  });
  for (final saved in [true, false]) {
    testWidgets('已办操作不能重发，只有保存成功才沿用首轮对话：$saved', (tester) async {
      final service = _Service();
      await _mount(tester, service);
      await _ask(tester, '请续借这本书');
      final emit = service.lastTools!.onTask;
      emit(
        AiLedgerReceipt(
          BigInt.one,
          'renew_library_loans',
          '图书',
          AiLedgerState.verified,
          null,
          null,
        ),
      );
      emit(AiTaskFinished(stop: AiTaskStop.finished, historySaved: saved));
      await _reply(tester, service, '');
      expect(find.textContaining('已核实生效'), findsOneWidget);
      expect(find.byTooltip('重新提问'), findsNothing);
      expect(
        find.textContaining('本轮未保存到历史'),
        saved ? findsNothing : findsOneWidget,
      );
      await _ask(tester, '查看借阅清单');
      expect(service.ids, ['saved-1', saved ? 'saved-1' : 'saved-2']);
      expect(service.prompts, ['请续借这本书', '查看借阅清单']);
      await _reply(tester, service, '查看借阅');
    });
  }
  _campusTests();
  _agendaTests();
  _guideTests();
  _profileTests();
  _streamTests();
  _markdownTests();
  _layoutTests();
  _historyTests();
}

void _profileTests() {
  testWidgets('注销时同时关闭设置和助手，不再读取已失效的服务', (tester) async {
    final service = _Service();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(navigatorKey: navigator, home: const Scaffold()),
    );
    unawaited(
      navigator.currentState!.push<void>(
        MaterialPageRoute(builder: (_) => AiChatPage(service: service)),
      ),
    );
    await tester.pumpAndSettle();
    await _press(tester, '模型服务');
    expect(find.byType(AiSettingsPage), findsOneWidget);
    final reads = service.reads;
    service.readError = const AiException('账号或模型服务已变更');
    navigator.currentState!.popUntil((route) => route.isFirst);
    await tester.pumpAndSettle();
    expect(find.byType(AiChatPage, skipOffstage: false), findsNothing);
    expect(service.reads, reads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未配置时引导设置，返回后更新，切换服务后显示新的首项', (tester) async {
    final service = _Service()..items = [];
    await _mount(tester, service);
    expect(find.text('UBAA 助手'), findsOneWidget);
    expect(find.text('设置模型服务'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.tap(find.text('设置模型服务'));
    await tester.pumpAndSettle();
    expect(find.byType(AiSetupPage), findsOneWidget);
    service.items = [_one, _two];
    Navigator.pop(tester.element(find.byType(AiSetupPage)), true);
    await tester.pumpAndSettle();
    expect(find.textContaining('model-a'), findsOneWidget);
    await _press(tester, '切换模型');
    await _tapText(tester, '备用服务 · model-b');
    expect(find.textContaining('model-b'), findsOneWidget);
    expect(find.textContaining('model-a'), findsNothing);
    expect(service.prompts, isEmpty);
  });

  testWidgets('读取失败可重试，空白输入不发请求', (tester) async {
    final service = _Service()..readError = const AiException('配置暂时不可用');
    await _mount(tester, service);
    expect(find.text('配置暂时不可用'), findsOneWidget);
    service.readError = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    await _ask(tester, '   ');
    expect(service.prompts, isEmpty);
    expect(service.reads, 2);
  });
}

void _streamTests() {
  testWidgets('按增量展示，停止取消订阅，保留已有回答且下一次仅发送新问题', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '  第一个问题  ');
    final first = service.output;
    first.add('前半段');
    await tester.pump();
    expect(find.textContaining('前半段', findRichText: true), findsWidgets);
    first.add('后半段');
    await tester.pump();
    expect(
      tester.widget<MarkdownBody>(find.byType(MarkdownBody)).data,
      '前半段后半段',
    );
    await tester.tap(find.byTooltip('停止生成'));
    await tester.pumpAndSettle();
    expect(first.hasListener, isFalse);
    expect(find.text('已停止生成'), findsOneWidget);
    await _ask(tester, '新的问题');
    first.add('迟到内容');
    service.output.add('第二个回答');
    await service.output.close();
    await tester.pumpAndSettle();
    expect(service.prompts, ['第一个问题', '新的问题']);
    expect(
      tester
          .widgetList<MarkdownBody>(find.byType(MarkdownBody))
          .map((w) => w.data),
      unorderedEquals(['前半段后半段', '第二个回答']),
    );
    expect(find.byTooltip('发送'), findsOneWidget);
  });

  testWidgets('流中断保留回答，只展示安全提示，同步异常也能恢复', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '问题');
    service.output
      ..add('已收到的正文')
      ..addError(const AiException('服务暂不可用'));
    await tester.pumpAndSettle();
    expect(find.text('服务暂不可用'), findsOneWidget);
    expect(find.textContaining('已收到的正文', findRichText: true), findsWidgets);
    expect(service.output.hasListener, isFalse);
    service.sendError = StateError('不应展示的原始内容');
    await _ask(tester, '再次提问');
    await tester.pumpAndSettle();
    expect(find.textContaining('不应展示的原始内容'), findsNothing);
    expect(find.text('回答中断。'), findsOneWidget);
    await _tapText(tester, '编辑后重试');
    expect(tester.widget<TextField>(chatInput).controller!.text, '再次提问');
    expect(service.prompts, ['问题', '再次提问']);
    expect(find.byTooltip('发送'), findsOneWidget);
  });

  testWidgets('服务实例切换和退出页面取消订阅，不沿用旧内容或草稿', (tester) async {
    final first = _Service(), second = _Service()..items = [_two];
    await _mount(tester, first);
    await _ask(tester, '先前问题');
    first.output.add('先前回答');
    await tester.pump();
    await tester.enterText(find.byType(TextField), '未发送的输入');
    await _mount(tester, second);
    expect(first.output.hasListener, isFalse);
    expect(find.textContaining('先前', findRichText: true), findsNothing);
    expect(find.text('未发送的输入'), findsNothing);
    await _ask(tester, '新问题');
    await tester.pumpWidget(const SizedBox.shrink());
    expect(second.output.hasListener, isFalse);
  });
}

void _markdownTests() {
  testWidgets('Markdown 保留格式，图片只展示替代文字，链接没有点击行为，复制保留原文', (tester) async {
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '示例');
    const source =
        '**加粗**\n\n[说明](https://example.org)\n\n![示意图](https://example.org/image.png)';
    service.output.add(source);
    await service.output.close();
    await tester.pumpAndSettle();
    final body = find.byType(MarkdownBody);
    expect(tester.widget<MarkdownBody>(body).data, source);
    expect(find.text('加粗', findRichText: true), findsWidgets);
    expect(find.text('示意图', findRichText: true), findsWidgets);
    expect(
      find.descendant(of: body, matching: find.byType(Image)),
      findsNothing,
    );
    final label = tester
        .widgetList<RichText>(
          find.descendant(of: body, matching: find.byType(RichText)),
        )
        .singleWhere((w) => w.text.toPlainText() == '说明');
    expect((label.text as TextSpan).recognizer, isNull);
    label.text.visitChildren((span) {
      if (span is TextSpan) expect(span.recognizer, isNull);
      return true;
    });
    await tester.tap(find.byTooltip('复制回答'));
    await tester.pump();
    expect(copied, source);
  });
}

void _layoutTests() {
  testWidgets('窄屏键盘弹起时跟随回答，向上翻阅不抢滚动位置', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 690));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '长回答');
    service.output.add('内容\n\n' * 30);
    await tester.pump();
    await tester.pump();
    final viewport = find.byType(Scrollable).first;
    final before = tester.getSize(viewport).height;
    tester.view.viewInsets = FakeViewPadding(
      bottom: 230 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetViewInsets);
    await tester.pump();
    await tester.pump();
    expect(find.byTooltip('停止生成').hitTestable(), findsOneWidget);
    expect(tester.getSize(viewport).height, lessThan(before));
    final scroll = tester.state<ScrollableState>(viewport).position;
    expect(scroll.extentBefore, lessThan(2));
    await tester.drag(viewport, const Offset(0, 180));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scroll.extentBefore, greaterThan(80));
    service.output.add('后续内容');
    await tester.pump();
    await tester.pump();
    expect(scroll.extentBefore, greaterThan(80));
    await _press(tester, '回到底部');
    expect(scroll.extentBefore, lessThan(2));
    await service.output.close();
  });

  testWidgets('桌面快捷键发送，生成期间不重复提交', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1220, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _Service();
    await _mount(tester, service);
    expect(tester.getSize(find.byType(TextField)).width, lessThan(960));
    expect(find.textContaining('Enter 发送'), findsOneWidget);
    final modifier = defaultTargetPlatform == TargetPlatform.macOS
        ? LogicalKeyboardKey.metaLeft
        : LogicalKeyboardKey.controlLeft;
    await tester.enterText(find.byType(TextField), '问题');
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.enterText(find.byType(TextField), '下一条');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(modifier);
    expect(service.prompts, ['问题']);
    await tester.tap(find.byTooltip('停止生成'));
    await tester.pumpAndSettle();
    expect(find.text('下一条'), findsOneWidget);
  }, variant: TargetPlatformVariant.desktop());
}
