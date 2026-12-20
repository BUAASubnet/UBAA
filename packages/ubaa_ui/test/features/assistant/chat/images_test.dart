import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'harness.dart';

final _image = AiImageAttachment(
  bytes: base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
  ),
  width: 1,
  height: 1,
);

Future<void> _open(
  WidgetTester tester,
  ChatTestService service, [
  AiImagePicker? picker,
]) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AiChatPage(service: service, pickImage: picker),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('宿主未提供选图时隐藏入口', (tester) async {
    await _open(tester, ChatTestService());
    expect(find.byTooltip('添加图片'), findsNothing);
  });

  testWidgets('预览、移除和纯图发送', (tester) async {
    final service = ChatTestService();
    await _open(tester, service, () async => _image);
    await pressChatButton(tester, '添加图片');
    expect(find.byType(Image), findsWidgets);
    expect(find.text('图片将发给所选模型，请确认不含密码或敏感证件'), findsOneWidget);
    await pressChatButton(tester, '移除图片 1');
    expect(find.byTooltip('移除图片 1'), findsNothing);
    await pressChatButton(tester, '添加图片');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(service.prompts, ['']);
    expect(service.lastImages, [_image]);
    expect(find.byTooltip('移除图片 1'), findsNothing);
    await service.output.close();
    await tester.pumpAndSettle();
  });

  testWidgets('不支持视觉的模型阻止图文发送，移除后恢复', (tester) async {
    final service = ChatTestService()
      ..items = [
        primaryProfile.copyWith(
          probe: (
            vision: AiSupport.unsupported,
            streaming: AiSupport.unknown,
            tools: AiSupport.unknown,
            reasoning: AiSupport.unknown,
            nonStreaming: false,
          ),
        ),
      ];
    await _open(tester, service, () async => _image);
    await pressChatButton(tester, '添加图片');
    await tester.enterText(chatInput, '读图');
    await tester.pump();
    expect(find.text('当前模型不支持图片输入，请切换支持视觉的模型或移除图片'), findsOneWidget);
    await tester.tap(find.byTooltip('发送'));
    expect(service.prompts, isEmpty);
    await pressChatButton(tester, '移除图片 1');
    await tester.tap(find.byTooltip('发送'));
    await tester.pump();
    expect(service.prompts, ['读图']);
    await service.output.close();
    await tester.pumpAndSettle();
  });

  testWidgets('最多四张，账号切换清空附件', (tester) async {
    var calls = 0;
    await _open(tester, ChatTestService(), () async {
      calls++;
      return _image;
    });
    for (var index = 0; index < 5; index++) {
      await pressChatButton(tester, '添加图片');
    }
    expect(calls, 4);
    expect(find.byTooltip('移除图片 4'), findsOneWidget);
    await _open(tester, ChatTestService(), () async => _image);
    expect(find.byTooltip('移除图片 1'), findsNothing);
  });

  testWidgets('进入临时对话丢弃已选图片和迟到结果', (tester) async {
    final pending = Completer<AiImageAttachment?>();
    var calls = 0;
    await _open(
      tester,
      ChatTestService(),
      () async => ++calls == 1 ? _image : pending.future,
    );
    await pressChatButton(tester, '添加图片');
    await pressChatButton(tester, '添加图片');
    await pressChatButton(tester, '临时对话');
    pending.complete(_image);
    await tester.pumpAndSettle();
    expect(find.byTooltip('移除图片 1'), findsNothing);
  });
}
