import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/app/navigation/shell_inputs.dart';
import 'package:ubaa_ui/src/features/assistant/assistant_shell.dart';
import 'package:ubaa_ui/src/features/assistant/chat.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_access.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';

import '../../spoc_classroom/fixture.dart';
import 'harness.dart';

AiHistoryCard _citation(ClassroomFixture fixture) => (
  kind: AiHistoryCardKind.recording,
  linked: false,
  coverage: AiTaskCoverage.partial,
  fetchedAtMs: 123,
  rows: [
    (
      title: '字幕 · 导数的定义',
      reference: null,
      date: null,
      start: null,
      end: null,
      subtitle: null,
      badge: null,
      notArranged: false,
      remaining: null,
      available: null,
      restriction: null,
      recording: (
        kcid: fixture.kcid,
        courseId: fixture.data.courseId,
        subId: fixture.period(ClassroomStatus.replay).subId,
        seconds: 65,
      ),
    ),
  ],
);

void main() {
  testWidgets('思考默认折叠，展开后接收增量，重新认证和停止清空', (tester) async {
    final service = ChatTestService();
    await tester.pumpWidget(MaterialApp(home: AiChatPage(service: service)));
    await tester.pumpAndSettle();
    await askChat(tester, '查课表');
    final emit = service.lastTools!.onTask;
    expect(find.text('思考过程'), findsNothing);
    emit(const AiReasoningDelta('核对'));
    await tester.pump();
    expect(find.text('核对'), findsNothing);
    await tapChatText(tester, '思考过程');
    emit(const AiReasoningDelta('时间'));
    await tester.pump();
    expect(find.text('核对时间'), findsOneWidget);
    emit(AiTaskAuthentication(cancel: () {}, continuesWith: (_) => false));
    await tester.pump();
    expect(find.text('思考过程'), findsNothing);
    emit(const AiReasoningDelta('新内容'));
    await tester.pump();
    await pressChatButton(tester, '停止生成');
    expect(find.text('思考过程'), findsNothing);
  });

  for (final history in [false, true]) {
    testWidgets('${history ? '历史' : '实时'}录播引文复核课程、课节并从指定位置播放', (tester) async {
      setViewport(tester);
      final fixture = await ClassroomFixture.load();
      final playback = MemoryVideoPlaybackCapability();
      final card = _citation(fixture);
      final service = ChatTestService();
      var current = false;
      final shell = AssistantShell(
        current: () => current,
        details: ShellDetailInputs(
          assignmentAccess: AssignmentDetailAccess(
            classroom: fixture.access(playback: playback),
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: AiChatPage(service: service, device: () => shell),
        ),
      );
      await tester.pumpAndSettle();
      if (history) {
        service.history.add(chatItem('old', '复习'));
        service.records['old'] = [
          const AiMessage(text: '讲了什么', fromUser: true),
          AiMessage(text: '摘要', fromUser: false, cards: [card]),
        ];
        await pressChatButton(tester, '历史对话');
        await tapChatText(tester, '复习');
      } else {
        await askChat(tester, '讲了什么');
        service.lastTools!.onTask(AiReadCard(card));
        await replyToChat(tester, service, '摘要');
      }
      expect(find.text('课堂录播'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.text('摘要', findRichText: true)).dy,
        lessThan(tester.getTopLeft(find.text('课堂录播')).dy),
      );
      expect(find.text('字幕 · 导数的定义'), findsOneWidget);
      await tapChatText(tester, '01:05');
      expect(fixture.sessionCalls, isEmpty);
      expect(find.textContaining('无法打开录播'), findsOneWidget);
      current = true;
      await tapChatText(tester, '01:05');
      expect(fixture.catalogCalls, [fixture.kcid]);
      expect(find.byType(ClassroomPlayerPage), findsOneWidget);
      expect(
        playback.lastPlayback!.state.value.position,
        const Duration(seconds: 65),
      );
    });
  }
}
