import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';

import 'fixture.dart';

class _Memory extends Fake implements AiMemoryService {
  final saved = <({String topic, String text, AiMemoryStudy study})>[];
  @override
  Future<void> save({
    String? id,
    required AiMemoryKind kind,
    required String topic,
    required String text,
    AiMemoryStudy? study,
  }) async {
    expect(kind, AiMemoryKind.learningExperience);
    saved.add((topic: topic, text: text, study: study!));
  }
}

class _Study extends Fake implements RecordingStudyService, AiService {
  @override
  final _Memory memories = _Memory();
  final changes = StreamController<void>.broadcast();
  @override
  Stream<void> get recordingInvalidated => changes.stream;
}

void main() {
  late ClassroomFixture fixture;
  late _Study study;
  late MemoryVideoPlaybackCapability playback;
  Future<void> open(WidgetTester tester, {bool assistant = true}) async {
    fixture = await ClassroomFixture.load();
    study = _Study();
    addTearDown(study.changes.close);
    playback = MemoryVideoPlaybackCapability();
    setViewport(tester, width: 380, height: 850);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(
          playback: playback,
          study: assistant ? study : null,
        ),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );
    await tapAndSettle(tester, find.byTooltip('本机学习'));
  }

  testWidgets('未配置助手也能按讲解、时间和页码找 PPT，并跳到真实换页点', (tester) async {
    await open(tester, assistant: false);
    await tapAndSettle(tester, find.widgetWithText(ChoiceChip, 'PPT'));
    for (final term in ['点击 片段', '00:04', '第1页']) {
      await tester.enterText(find.byType(TextField).last, term);
      await tester.pumpAndSettle();
      expect(find.textContaining('第 1 页 · 00:03'), findsOneWidget);
    }
    final teacher = playback.lastPlayback;
    await tapAndSettle(tester, find.textContaining('第 1 页 · 00:03'));
    expect(playback.lastPlayback, isNot(same(teacher)));
    expect(
      playback.lastPlayback!.state.value.position,
      const Duration(seconds: 3),
    );
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('自测按本次对照结果归纳薄弱点，仅在明确收藏后保存本人笔记', (tester) async {
    await open(tester);
    await tapAndSettle(tester, find.text('自测'));
    expect(find.textContaining('如何定位片段？'), findsOneWidget);
    expect(find.textContaining('选择时间点。'), findsNothing);
    final question = find.ancestor(
      of: find.textContaining('如何定位片段？'),
      matching: find.byType(Card),
    );
    await tapAndSettle(
      tester,
      find.descendant(of: question, matching: find.text('对照答案')),
    );
    expect(find.textContaining('选择时间点。'), findsOneWidget);
    await tapAndSettle(tester, find.text('没答对'));
    expect(find.textContaining('需复习 1'), findsOneWidget);
    expect(find.textContaining('课堂介绍'), findsWidgets);
    final bookmark = find.descendant(
      of: question,
      matching: find.byTooltip('收藏知识点'),
    );
    await tester.ensureVisible(bookmark);
    await tapAndSettle(tester, bookmark);
    expect(study.memories.saved, isEmpty);
    await tester.enterText(find.widgetWithText(TextField, '我的笔记'), '重新练习时间定位');
    await tester.ensureVisible(find.text('确认收藏'));
    await tapAndSettle(tester, find.text('确认收藏'));
    final saved = study.memories.saved.single;
    expect(saved.study.favorite, isTrue);
    expect(saved.study.course, fixture.data.title);
    expect(saved.text, contains('重新练习时间定位'));
    expect(saved.text, contains('00:03'));
    expect(saved.text, isNot(contains('选择时间点。')));
    expect(saved.text, isNot(contains('fixtureTeacher')));
    study.changes.add(null);
    await tester.pumpAndSettle();
    expect(find.text('自测'), findsOneWidget);
    expect(find.textContaining('需复习 1'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });
}
