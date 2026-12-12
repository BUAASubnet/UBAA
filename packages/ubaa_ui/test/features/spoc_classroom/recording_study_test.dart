import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';
import 'fixture.dart';

class _Study implements RecordingStudyService {
  final calls = <RecordingStudyRequest>[];
  final changes = StreamController<void>.broadcast();
  @override
  Stream<void> get recordingInvalidated => changes.stream;
  @override
  Future<List<AiModelProfile>> profiles() async => const [
    AiModelProfile(
      id: 'fixture',
      name: '合成模型',
      baseUrl: 'https://demo.example.org',
      model: 'test',
    ),
  ];
  @override
  Stream<RecordingStudyReply> askRecording(
    RecordingStudyRequest request, {
    required AiModelProfile expectedProfile,
  }) async* {
    expect(expectedProfile.id, 'fixture');
    calls.add(request);
    yield RecordingStudyReply(
      answer: request.task == RecordingStudyTask.question ? '答案 [1]' : null,
      citations: request.task == RecordingStudyTask.question
          ? const [
              (
                number: 1,
                source: '逐字稿',
                beginMs: 3000,
                excerpt: '点击时间点可以跳到相应片段。',
                answer: null,
              ),
              (
                number: 2,
                source: '课堂摘要',
                beginMs: null,
                excerpt: '本节展示课堂回放。',
                answer: null,
              ),
            ]
          : const [],
    );
  }
}

void main() {
  late ClassroomFixture fixture;
  late _Study study;
  late MemoryVideoPlaybackCapability playback;
  Future<void> open(WidgetTester tester, ClassroomStatus status) async {
    fixture = await ClassroomFixture.load();
    study = _Study();
    addTearDown(study.changes.close);
    playback = MemoryVideoPlaybackCapability();
    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(playback: playback, study: study),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(status),
      ),
    );
  }

  testWidgets('直播不提供回放问答', (tester) async {
    await open(tester, ClassroomStatus.live);
    expect(find.byTooltip('课堂问答'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });
  testWidgets('明确接收方后才发送本节资料，引用定位到真实起点，摘要无播放按钮', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('课堂问答'));
    expect(find.textContaining('demo.example.org'), findsOneWidget);
    expect(find.textContaining('最多 3 条'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '如何点击时间点？');
    expect(study.calls, isEmpty);
    await tapAndSettle(tester, find.text('同意并发送'));
    final request = study.calls.single;
    expect(request.courseId, fixture.data.courseId);
    expect(request.subId, fixture.period(ClassroomStatus.replay).subId);
    expect(request.resourceGuid, 'fixtureTeacher');
    expect(request.transcript!.segments.last.beginMs, 3000);
    expect(request.summary!.chapters, isNotEmpty);
    expect(find.text('答案 [1]'), findsOneWidget);
    expect(find.textContaining('无时间标记'), findsOneWidget);
    final stamp = find.textContaining('回放 00:03');
    await tester.ensureVisible(stamp);
    await tapAndSettle(tester, stamp);
    expect(
      playback.lastPlayback!.state.value.position,
      const Duration(seconds: 3),
    );
    await tester.pump(const Duration(seconds: 4));
  });
  testWidgets('薄弱点需要自述，复习无证据不猜测，账号失效关闭问答', (tester) async {
    await open(tester, ClassroomStatus.replay);
    await tapAndSettle(tester, find.byTooltip('课堂问答'));
    await tapAndSettle(tester, find.text('薄弱点'));
    await tapAndSettle(tester, find.text('同意并发送'));
    expect(study.calls, isEmpty);
    expect(find.textContaining('请描述'), findsOneWidget);
    await tapAndSettle(tester, find.text('重点复习'));
    await tapAndSettle(tester, find.text('同意并发送'));
    expect(study.calls.single.task, RecordingStudyTask.review);
    expect(find.textContaining('没有找到可引用'), findsOneWidget);
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('同意并发送'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
  });
}
