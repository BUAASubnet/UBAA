import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/classroom_panels.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_controls.dart';
import 'package:ubaa_ui/src/features/spoc_classroom/player_page.dart';

import 'fixture.dart';

void main() {
  testWidgets('全屏切换倍速后按钮文案与菜单高亮同步更新，不再停留在 1×', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(playback: capability),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );
    await tapAndSettle(tester, find.byTooltip('全屏'));
    await tapAndSettle(tester, find.text('倍速'));
    await tapAndSettle(tester, find.text('1.5×'));
    expect(capability.lastPlayback!.state.value.rate, 1.5);
    expect(find.text('1.5×'), findsOneWidget);

    await tapAndSettle(tester, find.text('1.5×'));
    final checks = tester.widgetList<Icon>(find.byIcon(Icons.check)).toList();
    final activeChecks = checks.where(
      (i) => i.color != null && i.color != Colors.transparent,
    );
    expect(activeChecks, hasLength(1));
    final highlighted = tester.widget<Text>(find.text('1.5×').last);
    expect(highlighted.style?.fontWeight, FontWeight.w600);
    await tapAndSettle(tester, find.text('1.5×').last);
    await tapAndSettle(tester, find.byTooltip('退出全屏'));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('播放器支持右侧长按临时倍速、左右上下滑调亮度音量及横向拖动进度', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability(
      duration: const Duration(minutes: 10),
    );
    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(playback: capability),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );
    final playback = capability.lastPlayback!;
    final controls = find.byType(ClassroomPlayerControls);
    final rect = tester.getRect(controls);

    // 1. 右侧长按倍速 -> 松手恢复 1.0×
    final longPress = await tester.startGesture(
      Offset(rect.right - 40, rect.center.dy),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    expect(playback.state.value.rate, 2.0);
    expect(find.textContaining('2.0× 倍速播放中'), findsOneWidget);
    await longPress.up();
    await tester.pumpAndSettle();
    expect(playback.state.value.rate, 1.0);

    // 2. 左侧垂直下滑调暗亮度
    await tester.dragFrom(
      Offset(rect.left + 40, rect.center.dy - 20),
      const Offset(0, 80),
    );
    await tester.pumpAndSettle();
    final dimBoxes = tester.widgetList<ColoredBox>(
      find.descendant(
        of: find.byType(ClassroomPlayerPage),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(
      dimBoxes.any((b) => b.color.r == 0 && b.color.a > 0 && b.color.a < 1),
      isTrue,
    );

    // 3. 右侧垂直下滑调低音量
    await tester.dragFrom(
      Offset(rect.right - 40, rect.center.dy - 20),
      const Offset(0, 80),
    );
    await tester.pumpAndSettle();
    expect(playback.state.value.volume, lessThan(1.0));

    // 4. 横向向右拖动跳转进度
    await tester.dragFrom(rect.center, const Offset(100, 0));
    await tester.pumpAndSettle();
    expect(playback.state.value.position, greaterThan(Duration.zero));
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('控件自动隐藏后点击视频可重新唤起与隐藏，长按倍速与上下滑动不误唤起', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability(
      duration: const Duration(minutes: 10),
    );
    setViewport(tester, width: 420, height: 900);
    await pumpClassroom(
      tester,
      ClassroomPlayerPage(
        access: fixture.access(playback: capability),
        courseId: fixture.data.courseId,
        courseTitle: fixture.data.title,
        session: fixture.period(ClassroomStatus.replay),
      ),
    );
    final controls = find.byType(ClassroomPlayerControls);
    final opacityFinder = find.descendant(
      of: controls,
      matching: find.byType(AnimatedOpacity),
    );
    double opacity() => tester.widget<AnimatedOpacity>(opacityFinder).opacity;
    final rect = tester.getRect(controls);

    await tester.pump(const Duration(seconds: 4));
    expect(opacity(), 0);

    await tester.tapAt(rect.center);
    await tester.pump();
    expect(opacity(), 1);

    await tester.tapAt(rect.center);
    await tester.pump();
    expect(opacity(), 0);

    final longPress = await tester.startGesture(
      Offset(rect.right - 40, rect.center.dy),
    );
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await longPress.up();
    await tester.pumpAndSettle();
    expect(opacity(), 0);

    await tester.dragFrom(
      Offset(rect.left + 40, rect.center.dy - 20),
      const Offset(0, 80),
    );
    await tester.pumpAndSettle();
    expect(opacity(), 0);

    await tester.tapAt(rect.center);
    await tester.pump();
    expect(opacity(), 1);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('1000 条逐字稿虚拟列表仅挂载可见项且支持搜索跳转', (tester) async {
    final segments = [
      for (var i = 0; i < 1000; i++)
        ClassroomTranscriptSegment(
          beginMs: i * 4000,
          endMs: (i + 1) * 4000,
          text: i == 500 ? '这是第 500 段的检索关键词' : '第 $i 段语音识别文本内容',
        ),
    ];
    final load = ClassroomLoad(
      () async => ClassroomTranscript(segments: segments),
    )..ensure();
    final position = ValueNotifier(Duration.zero);
    addTearDown(position.dispose);
    Duration? sought;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ClassroomTranscriptPanel(
            load: load,
            position: position,
            onSeek: (d) => sought = d,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('第 0 段'), findsOneWidget);
    expect(find.textContaining('第 999 段'), findsNothing);

    await tester.enterText(find.byType(TextField), '检索关键词');
    await tester.pumpAndSettle();
    expect(find.text('1/1'), findsOneWidget);
    expect(find.textContaining('第 500 段'), findsOneWidget);

    await tester.tap(find.textContaining('第 500 段'));
    expect(sought, const Duration(milliseconds: 500 * 4000));
  });
}
