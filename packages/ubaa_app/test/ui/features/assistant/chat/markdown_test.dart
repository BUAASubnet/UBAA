import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat.dart';
import 'package:ubaa_app/src/ui/features/assistant/chat_message.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import 'harness.dart';

class _TestUrlLauncher extends UrlLauncherPlatform {
  @override
  get linkDelegate => null;
  final urls = <String>[];
  bool result = true;
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    urls.add(url);
    return result;
  }
}

List<String> _clipboard(WidgetTester tester) {
  final values = <String>[];
  final messenger = tester.binding.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.setData') {
      values.add((call.arguments as Map)['text'] as String);
    }
    return null;
  });
  addTearDown(
    () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
  return values;
}

Future<void> _message(
  WidgetTester tester,
  String source, {
  bool scrollable = false,
}) async {
  Widget content = Align(
    alignment: Alignment.topLeft,
    child: SizedBox(
      width: 290,
      child: AiChatMessage(
        model: '演示模型',
        answer: source,
        generating: false,
        stopped: false,
      ),
    ),
  );
  if (scrollable) {
    content = SingleChildScrollView(child: content);
  }
  await tester.pumpWidget(MaterialApp(home: Scaffold(body: content)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('宽表仅横向滚动，图片均为本机文字，点击 http/https 链接与行内代码网址均提供打开与复制并在打开失败时降级复制', (
    tester,
  ) async {
    final originalLauncher = UrlLauncherPlatform.instance;
    final launcher = _TestUrlLauncher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

    final copied = _clipboard(tester);
    const source = '''
| **课程名称** | 上课日期及教学周 | [地点](https://example.org) | 备注 |
|---|---|---|---|
| 编译原理与程序设计实践 | 2026-12-13 周日 | 第三教学楼 | ![表格图片](https://example.org/a.png) |

[**说明**](https://example.org/doc) <https://example.org/auto> [![嵌套](https://example.org/i)](https://example.org/img)

地址：`https://lib.buaa.edu.cn/request/ip`

![本机图片](file:///not-used.png) ![内嵌图片](data:image/png;base64,AA==)
''';
    await _message(tester, source);
    final body = find.byType(MarkdownBody);
    final table = find.descendant(of: body, matching: find.byType(Table));
    final horizontal = find.ancestor(
      of: table,
      matching: find.byType(SingleChildScrollView),
    );
    expect(
      tester.widget<SingleChildScrollView>(horizontal).scrollDirection,
      Axis.horizontal,
    );
    final before = tester.getTopLeft(table);
    await tester.drag(horizontal, const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(table).dx, lessThan(before.dx));
    expect(
      find.descendant(of: body, matching: find.byType(Image)),
      findsNothing,
    );
    for (final alt in ['表格图片', '嵌套', '本机图片', '内嵌图片']) {
      expect(find.textContaining(alt, findRichText: true), findsWidgets);
    }

    // 点击普通链接：弹出操作栏，支持打开链接
    final link = find.text('说明');
    await tester.tap(link);
    await tester.pumpAndSettle();
    expect(find.text('https://example.org/doc'), findsOneWidget);
    await tester.tap(find.text('打开链接'));
    await tester.pumpAndSettle();
    expect(launcher.urls, ['https://example.org/doc']);
    expect(copied, isEmpty);

    // 打开失败时降级复制
    launcher.result = false;
    await tester.tap(link);
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开链接'));
    await tester.pumpAndSettle();
    expect(copied, ['https://example.org/doc']);

    // 点击行内代码包裹的网址：支持直接复制链接
    await tester.tap(find.text('https://lib.buaa.edu.cn/request/ip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制链接'));
    await tester.pumpAndSettle();
    expect(copied.last, 'https://lib.buaa.edu.cn/request/ip');
    expect(tester.takeException(), isNull);
  });

  testWidgets('中文标点或汉字紧邻的裸网址、百分号编码网址与邮箱链接均可点击，代码块内网址不误识别', (tester) async {
    final originalLauncher = UrlLauncherPlatform.instance;
    final launcher = _TestUrlLauncher();
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = originalLauncher);

    final copied = _clipboard(tester);
    const source = '''
- 链接：https://soft.buaa.edu.cn/info/1014/2473.htm查看详情
- 详见https://soft.buaa.edu.cn/info/1095/2385.htm，截止（官网：www.buaa.edu.cn）
- 词条https://zh.wikipedia.org/wiki/%E5%8C%97%E8%88%AA和参考(https://example.org/a(1)). 与 [https://example.org/from](https://example.org/to)
- 联系：学工办，liuzejing@buaa.edu.cn，新主楼

```
https://example.org/in-code
```
''';
    await _message(tester, source, scrollable: true);

    Future<void> openTarget(String label, String action) async {
      final target = find.text(label);
      expect(target, findsOneWidget);
      await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
      await tester.tap(find.text(action));
      await tester.pumpAndSettle();
    }

    await openTarget('https://soft.buaa.edu.cn/info/1014/2473.htm', '打开链接');
    await openTarget('https://soft.buaa.edu.cn/info/1095/2385.htm', '打开链接');
    await openTarget('www.buaa.edu.cn', '打开链接');
    await openTarget(
      'https://zh.wikipedia.org/wiki/%E5%8C%97%E8%88%AA',
      '打开链接',
    );
    await openTarget('https://example.org/a(1)', '打开链接');
    await openTarget('https://example.org/from', '打开链接');
    expect(launcher.urls, [
      'https://soft.buaa.edu.cn/info/1014/2473.htm',
      'https://soft.buaa.edu.cn/info/1095/2385.htm',
      'http://www.buaa.edu.cn',
      'https://zh.wikipedia.org/wiki/%E5%8C%97%E8%88%AA',
      'https://example.org/a(1)',
      'https://example.org/to',
    ]);

    // 邮箱链接支持拉起邮件客户端及降级复制纯邮箱地址
    await openTarget('liuzejing@buaa.edu.cn', '发送邮件');
    expect(launcher.urls.last, 'mailto:liuzejing@buaa.edu.cn');

    launcher.result = false;
    await openTarget('liuzejing@buaa.edu.cn', '发送邮件');
    expect(copied.last, 'liuzejing@buaa.edu.cn');

    // 代码块内网址不弹出链接操作栏
    final codeUrl = find.text('https://example.org/in-code');
    await Scrollable.ensureVisible(tester.element(codeUrl), alignment: 0.5);
    await tester.pumpAndSettle();
    await tester.tap(codeUrl);
    await tester.pumpAndSettle();
    expect(find.text('打开链接'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行内代码不加按钮，代码块展示语言标签并分别复制，保留缩进和内部空行，整条仍复制原文', (tester) async {
    final copied = _clipboard(tester);
    const source =
        '行内 `x`\n\n```dart\n  a < b && c\n\n  d();\n```\n\n~~~\n第二块\n~~~';
    await _message(tester, source);
    expect(find.text('dart'), findsOneWidget);
    final buttons = find.byTooltip('复制代码');
    expect(buttons, findsNWidgets(2));
    expect(copied, isEmpty);
    for (final target in [
      buttons.first,
      buttons.last,
      find.byTooltip('复制回答'),
    ]) {
      await tester.tap(target);
      await tester.pump();
    }
    expect(copied, ['  a < b && c\n\n  d();', '第二块', source]);
  });

  testWidgets('划词只复制选中片段，不把整条回答或控件文案带入剪贴板', (tester) async {
    final copied = _clipboard(tester);
    await _message(tester, 'alpha beta gamma');
    final text = find.text('alpha beta gamma', findRichText: true);
    final copy = MaterialLocalizations.of(
      tester.element(text.first),
    ).copyButtonLabel;
    await tester.longPressAt(
      tester.getTopLeft(text.first) + const Offset(8, 9),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(copy));
    await tester.pump();
    expect(copied, ['alpha']);
  });

  testWidgets('来源与回执独立复制，回答不拼卡，摘要不带短引用和订单号', (tester) async {
    final copied = _clipboard(tester);
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await askChat(tester, '预约');
    final emit = service.lastTools!.onTask;
    service.output.add('模型说明');
    service.lastTools!.onCard(
      const AiToolCard(
        title: '预约',
        range: '',
        rows: [(title: '研讨室甲', timing: '12:00', source: null, location: null)],
        coverage: ['仅部分数据'],
        unknown: true,
      ),
    );
    emit(
      AiLedgerReceipt(
        1,
        'spaces_book_or_cancel',
        '研讨室甲 35031',
        AiLedgerState.uncertain,
        'shortref',
      ),
    );
    emit(const AiTaskFinished(stop: AiTaskStop.unknown));
    await service.output.close();
    await tester.pumpAndSettle();
    final cards = find.byTooltip('复制卡片摘要');
    expect(cards, findsNWidgets(2));
    for (final target in [cards.first, cards.last, find.byTooltip('复制回答')]) {
      await Scrollable.ensureVisible(tester.element(target), alignment: .5);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pump();
    }
    expect(copied, contains(contains('仅部分数据')));
    expect(copied, contains(contains('研讨室甲')));
    expect(copied, contains(contains('结果未知')));
    expect(copied.last, '模型说明');
    expect(copied.join(), isNot(contains('shortref')));
    expect(copied.join(), isNot(contains('35031')));
  });
}
