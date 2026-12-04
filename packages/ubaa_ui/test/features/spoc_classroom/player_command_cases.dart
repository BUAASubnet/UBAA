part of 'player_page_test.dart';

void _testPlayerCommands() {
  for (final (input, command) in [
    ('暂停', '暂停'),
    ('播放', '播放'),
    ('重播', '跳转'),
    ('进度条', '跳转'),
    ('倍速', '倍速'),
    ('章节', '跳转'),
    ('空格键', '暂停'),
    ('方向键', '跳转'),
  ]) {
    testWidgets('$input命令失败时提示错误并保留当前画面', (tester) async {
      final fixture = await ClassroomFixture.load();
      final capability = _RecordingPlayback();
      await _pumpPlayer(tester, fixture, playback: capability);
      final playback = capability.playbacks.single;
      if (input == '播放') await playback.memory.pause();
      if (input == '重播') {
        playback.memory.replaceState(
          const VideoPlaybackState(isCompleted: true),
        );
      }
      await tester.pump();
      playback.failCommand = command;

      switch (input) {
        case '播放' || '重播':
          await tester.tap(find.byTooltip('播放').first);
        case '进度条':
          await tester.drag(find.byType(Slider), const Offset(80, 0));
        case '倍速':
          await tapAndSettle(tester, find.text('倍速'));
          await tester.tap(find.text('1.5×'));
        case '章节':
          await tester.ensureVisible(find.text('课堂介绍'));
          await tester.tap(find.text('课堂介绍'));
        case '空格键':
          await tester.sendKeyEvent(LogicalKeyboardKey.space);
        case '方向键':
          await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        default:
          await tester.tap(find.byTooltip('暂停'));
      }
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('视频播放操作失败'), findsOneWidget);
      expect(find.byKey(ValueKey(_teacherUrl)), findsOneWidget);
      if (input == '重播' || input == '章节') {
        expect(playback.calls, ['播放', '跳转']);
      }
    });
  }

  testWidgets('手动播放跨入后台时，命令返回后再次暂停', (tester) async {
    final fixture = await ClassroomFixture.load();
    final manualPlay = Completer<void>();
    var playCount = 0;
    final capability = _RecordingPlayback(
      beforePlay: () async {
        if (++playCount == 2) {
          await manualPlay.future.timeout(const Duration(seconds: 5));
        }
      },
    );
    await _pumpPlayer(tester, fixture, playback: capability);
    final playback = capability.playbacks.single;
    await tapAndSettle(tester, find.byTooltip('暂停'));
    await tester.tap(find.byTooltip('播放').first);
    try {
      expect(playCount, 2);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      manualPlay.complete();
      await tester.pump();
      expect(playback.calls, ['播放', '暂停', '播放', '暂停', '暂停']);
      expect(playback.state.value.isPlaying, isFalse);
    } finally {
      if (!manualPlay.isCompleted) manualPlay.complete();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    }
  });

  testWidgets('终止错误后释放句柄，资料和键盘不再操作旧画面', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback();
    await _pumpPlayer(tester, fixture, playback: capability);
    final playback = capability.playbacks.single;
    playback.memory.replaceState(const VideoPlaybackState(error: '视频播放失败'));
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('课堂介绍'));
    await tapAndSettle(tester, find.text('课堂介绍'));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(playback.calls, ['播放', '释放']);
    expect(find.text('视频播放失败'), findsOneWidget);
    expect(find.text('切换到 PPT'), findsOneWidget);
  });
}
