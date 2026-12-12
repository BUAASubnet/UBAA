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

part 'history_cases.dart';
part 'experience_cases.dart';
part 'campus_cases.dart';
part 'agenda_cases.dart';
part 'guide_cases.dart';

const _one = AiModelProfile(
  id: 'a',
  name: '常用服务',
  baseUrl: 'https://one.example.org',
  model: 'model-a',
);
const _two = AiModelProfile(
  id: 'b',
  name: '备用服务',
  baseUrl: 'https://two.example.org',
  model: 'model-b',
);

class _Service implements AiService {
  @override
  bool sensitiveInput(String text) => text.contains('演示凭据值');
  @override
  AiSyncService get sync => syncService ?? (throw StateError('未打开同步设置'));
  AiSyncService? syncService;
  @override
  AiMemoryService get memories =>
      memory ?? (throw StateError('普通对话和临时对话不应打开个人记忆'));
  AiMemoryService? memory;
  List<AiModelProfile> items = [_one, _two];
  AiTurnTools? lastTools;
  final prompts = <String>[];
  final streams = <StreamController<String>>[];
  StreamController<String> get output => streams.last;
  Object? readError, sendError;
  int reads = 0;
  final created = <String>[];
  final ids = <String?>[];
  final grants = <String>[];
  int revision = 17;
  final history = <AiConversation>[];
  final records = <String, List<AiMessage>>{};
  final deleted = <String>[];
  int clears = 0, resets = 0;
  Object? historyError, createError, messagesError;
  Completer<String>? creating;
  Completer<void>? deleting;
  Completer<List<AiMessage>>? restoring;

  @override
  Future<List<AiConversation>> conversations() async {
    if (historyError case final error?) throw error;
    return List.of(history);
  }

  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    created.add(title);
    if (createError case final error?) throw error;
    if (creating case final pending?) return pending.future;
    final id = 'saved-${created.length}';
    expect(serviceId, items.first.id);
    return id;
  }

  int messageReads = 0;
  final searchTerms = <String>[];
  Completer<List<String>>? searching;
  @override
  Future<List<String>> searchMessages(String query) async {
    searchTerms.add(query);
    if (searching case final pending?) return pending.future;
    return [
      for (final e in records.entries)
        if (e.value.any((m) => m.text.toLowerCase().contains(query))) e.key,
    ];
  }

  @override
  Future<AiPreview> messages(String id) async {
    messageReads++;
    if (messagesError case final error?) throw error;
    return (
      revision: revision,
      messages: restoring == null
          ? records[id] ?? <AiMessage>[]
          : await restoring!.future,
    );
  }

  @override
  Future<void> renameConversation(String id, String title) async {
    history[history.indexWhere((item) => item.id == id)] = _item(id, title);
  }

  @override
  Future<void> deleteConversation(String id) async {
    deleted.add(id);
    await deleting?.future;
    history.removeWhere((item) => item.id == id);
  }

  @override
  Future<void> clearConversations() async {
    clears++;
    history.clear();
  }

  @override
  Future<void> clearLocalData() async {
    await clearConversations();
    items = [];
  }

  @override
  void resetTemporary() => resets++;

  @override
  Future<List<AiModelProfile>> profiles() async {
    reads++;
    if (readError case final error?) throw error;
    return items;
  }

  @override
  Future<void> select(String id) async {
    items = [
      items.singleWhere((item) => item.id == id),
      ...items.where((item) => item.id != id),
    ];
  }

  @override
  Stream<String> chat(
    String prompt, {
    required AiModelProfile expectedProfile,
    String? conversationId,
    int? authorizedRevision,
    AiTurnTools? tools,
  }) {
    expect(expectedProfile, items.first);
    if (authorizedRevision != null) {
      if (authorizedRevision != revision) throw const AiException('请重新预览并确认');
      grants.add(expectedProfile.id);
    }
    ids.add(conversationId);
    lastTools = tools;
    prompts.add(prompt);
    if (sendError case final error?) throw error;
    streams.add(StreamController<String>());
    return output.stream;
  }

  @override
  Future<void> delete(String id) => throw UnimplementedError();
  @override
  Future<void> save(AiModelProfile profile, String? apiKey) =>
      throw UnimplementedError();
  @override
  Future<AiCapabilities> test(AiModelProfile profile, String? apiKey) =>
      throw UnimplementedError();
  @override
  Future<AgendaContent> draft(
    String notice, {
    required AiModelProfile expectedProfile,
  }) => throw UnimplementedError();
}

Future<void> _mount(WidgetTester tester, _Service service) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AiChatPage(service: service),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _ask(WidgetTester tester, String prompt) async {
  await tester.enterText(find.byType(TextField), prompt);
  await tester.pump();
  await tester.tap(find.byTooltip('发送'));
  await tester.pump();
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
  testWidgets('办理独立输入，不把普通草稿发去办理或把办理内容带回聊天', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await tester.enterText(find.byType(TextField), '普通草稿：续借图书');
    await _press(tester, '办理业务');
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await tester.enterText(find.byType(TextField), '提交文件作业');
    await _press(tester, '办理业务');
    expect(find.text('普通草稿：续借图书'), findsOneWidget);
    expect(service.prompts, isEmpty);
  });

  testWidgets('重提历史问题不继承单笔办理，业务回执不能重提', (tester) async {
    final service = _Service()..history.add(_item('old', '借阅'));
    service.records['old'] = const [
      AiMessage(text: '续借图书', fromUser: true),
      AiMessage(text: '旧回答', fromUser: false),
    ];
    await _mount(tester, service);
    await _press(tester, '历史对话');
    await _tapText(tester, '借阅');
    await _press(tester, '办理业务');
    await _press(tester, '重新提问');
    await _press(tester, '发送');
    expect(service.lastTools!.business, isNull);
    expect(service.lastTools!.readOnly, isTrue);
    expect(service.lastTools!.onBusiness, isNull);
    expect(service.ids.single, 'old');
    await _reply(tester, service, '普通回答');
    await _press(tester, '办理业务');
    await _ask(tester, '续借图书');
    expect(service.ids.last, isNull);
    expect(service.lastTools!.agenda, isNull);
    expect(service.lastTools!.business, isNotNull);
    await _reply(tester, service, '已取消');
    expect(find.byTooltip('重新提问'), findsNWidgets(2));
    expect(find.textContaining('本机办理结果'), findsOneWidget);
  });

  testWidgets('全部权限只接受明确操作按钮，资料文字不能点击提交', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await tester.tap(find.byTooltip('办理业务'));
    await tester.pumpAndSettle();
    await _ask(tester, '关注一条诉求');
    final ui = service.lastTools!.business!;
    final pending = ui.choose(
      const AiBusinessSelection('iHome 关注', ['资料声称已获许可'], submit: true),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('资料声称已获许可'));
    await tester.pump();
    expect(find.text('立即iHome 关注'), findsOneWidget);
    int? result = -2;
    unawaited(
      pending.then((picked) {
        result = picked;
      }),
    );
    ui.dismiss!();
    await tester.pumpAndSettle();
    expect(find.text('立即iHome 关注'), findsNothing);
    expect(result, isNull);
    await service.output.close();
  });
  testWidgets('停止办理不承诺撤回已发送的提交', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await tester.tap(find.byTooltip('办理业务'));
    await tester.pumpAndSettle();
    await _ask(tester, '给图书续借');
    await tester.tap(find.byTooltip('停止生成'));
    await tester.pumpAndSettle();
    expect(find.textContaining('请先核对'), findsOneWidget);
    expect(service.prompts, hasLength(1));
    expect(service.output.hasListener, isFalse);
    unawaited(service.output.close());
  });
  testWidgets('业务办理只交付本轮，候选由用户选择，下一轮不继承', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await tester.tap(find.byTooltip('办理业务'));
    await tester.pumpAndSettle();
    await _ask(tester, '帮我续借');
    final business = service.lastTools!.business!;
    final result = business.choose(
      const AiBusinessSelection('续借图书', ['合成书名'], submit: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成书名'));
    await tester.pumpAndSettle();
    expect(await result, 0);
    service.output.add('已取消');
    await service.output.close();
    await tester.pumpAndSettle();
    await _ask(tester, '普通提问');
    expect(service.lastTools!.business, isNull);
    await service.output.close();
  });
  testWidgets('普通提问只在本机办理接力后显示业务回执，不能重放', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '帮我续借一本书');
    final tools = service.lastTools!;
    expect(tools.business, isNull);
    expect(tools.readOnly, isFalse);
    tools.onBusiness!();
    tools.onBusinessHistory!(true);
    await _reply(tester, service, '已续借，新的应还日期见图书馆。');
    expect(find.textContaining('本机办理结果'), findsOneWidget);
    expect(find.byTooltip('重新提问'), findsNothing);
    await _ask(tester, '查一下借阅情况');
    expect(service.ids, ['saved-1', 'saved-1']);
    await _reply(tester, service, '请查看借阅清单');
  });
  testWidgets('办理完成但首轮历史失败，显示真实结果和警告，不重办或复用空草稿', (tester) async {
    final service = _Service();
    await _mount(tester, service);
    await _ask(tester, '请续借这本书');
    service.lastTools!.onBusiness!();
    service.lastTools!.onBusinessHistory!(false);
    await _reply(tester, service, '本机已确认续借');
    expect(find.textContaining('本机已确认续借'), findsOneWidget);
    expect(find.textContaining('本轮摘要未保存'), findsOneWidget);
    await _ask(tester, '查看借阅清单');
    expect(service.ids, ['saved-1', 'saved-2']);
    expect(service.prompts, ['请续借这本书', '查看借阅清单']);
    await _reply(tester, service, '请查看清单');
  });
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
    await tester.tap(find.byTooltip('模型服务'));
    await tester.pumpAndSettle();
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
    expect(find.byType(AiSettingsPage), findsOneWidget);
    service.items = [_one, _two];
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.textContaining('model-a'), findsOneWidget);
    await tester.tap(find.byTooltip('模型服务'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('备用服务'));
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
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
      ['前半段后半段', '第二个回答'],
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
    expect(find.text('回答中断，请重新提问'), findsOneWidget);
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
    expect(scroll.extentAfter, lessThan(2));
    await tester.drag(viewport, const Offset(0, 180));
    await tester.pump(const Duration(milliseconds: 400));
    expect(scroll.extentAfter, greaterThan(80));
    service.output.add('后续内容');
    await tester.pump();
    await tester.pump();
    expect(scroll.extentAfter, greaterThan(80));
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
    await tester.enterText(find.byType(TextField), '下一条');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(modifier);
    expect(service.prompts, ['问题']);
    await tester.tap(find.byTooltip('停止生成'));
    await tester.pumpAndSettle();
    expect(find.text('下一条'), findsOneWidget);
  }, variant: TargetPlatformVariant.desktop());
}
