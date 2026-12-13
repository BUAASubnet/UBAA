import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/assistant/chat_message.dart';

import 'harness.dart';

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

Future<void> _message(WidgetTester tester, String source) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Align(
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
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _noLinks(InlineSpan span) {
  if (span is TextSpan) {
    expect(span.recognizer, isNull);
    span.children?.forEach(_noLinks);
  }
}

void main() {
  testWidgets('宽表仅横向滚动，嵌套链接、自动链接和图片均为本机文字', (tester) async {
    const source = '''
| **课程名称** | 上课日期及教学周 | [地点](https://example.org) | 备注 |
|---|---|---|---|
| 编译原理与程序设计实践 | 2026-12-13 周日 | 第三教学楼 | ![表格图片](https://example.org/a.png) |

[**说明**](https://example.org/doc) <https://example.org> [![嵌套](https://example.org/i)](https://example.org)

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
    for (final text in tester.widgetList<RichText>(
      find.descendant(of: body, matching: find.byType(RichText)),
    )) {
      _noLinks(text.text);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('行内代码不加按钮，代码块分别复制，保留缩进和内部空行，整条仍复制原文', (tester) async {
    final copied = _clipboard(tester);
    const source =
        '行内 `x`\n\n```dart\n  a < b && c\n\n  d();\n```\n\n~~~\n第二块\n~~~';
    await _message(tester, source);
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

  testWidgets('思考提示只在首段文本前可展开，分片不重建上一轮 Markdown', (tester) async {
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await askChat(tester, '第一问');
    await replyToChat(tester, service, '上一轮');
    await askChat(tester, '第二问');
    await tester.pumpAndSettle();
    await tapChatText(tester, '思考中…');
    expect(find.textContaining('等待模型返回内容'), findsOneWidget);
    final previous = find.byWidgetPredicate(
      (w) => w is MarkdownBody && w.data == '上一轮',
    );
    final original = tester.widget(previous);
    service.output.add('第二');
    await tester.pumpAndSettle();
    expect(find.text('思考中…'), findsNothing);
    service.output.add('轮');
    await tester.pumpAndSettle();
    expect(tester.widget(previous), same(original));
    expect(find.text('第二轮', findRichText: true), findsWidgets);
    await service.output.close();
    await tester.pumpAndSettle();
    expect(service.prompts, ['第一问', '第二问']);
  });

  testWidgets('来源与回执独立复制，回答不拼卡，摘要不带短引用和订单号', (tester) async {
    final copied = _clipboard(tester);
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await askChat(tester, '预约');
    final emit = service.lastTools!.onTask!;
    service.output.add('模型说明');
    emit(
      const AiTaskDelivery(
        [
          (
            queryId: 3,
            kind: AiTaskRead.venues,
            coverage: AiTaskCoverage.partial,
            resolvedRoute: ConnectionMode.direct,
            fetchedAtMs: null,
            sources: <AiTaskEvidence>[],
            rows: <AiTaskRow>[
              (
                title: '研讨室甲',
                date: '2026-12-14',
                reference: 'shortref',
                start: null,
                end: null,
                available: true,
                notArranged: false,
                remaining: null,
                restriction: null,
              ),
            ],
          ),
        ],
        (
          nextExam: null,
          nextExamStart: null,
          boundary: null,
          loans: <String, AiTaskFinding>{},
          venues: <String, AiTaskFinding>{},
        ),
      ),
    );
    emit(
      const AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.reserve,
        reference: 'shortref',
        status: AiTaskWriteStatus.unknown,
        orderId: 35031,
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
    expect(copied.first, contains('仅部分数据'));
    expect(copied.first, contains('研讨室甲'));
    expect(copied[1], contains('待核对'));
    expect(copied.last, '模型说明');
    expect(copied.join(), isNot(contains('shortref')));
    expect(copied.join(), isNot(contains('35031')));
  });
}
