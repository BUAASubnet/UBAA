import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/coursework/spoc_classroom_access.dart'
    show ClassroomPlayer;
import 'package:ubaa_ui/src/features/spoc_classroom/player_controls.dart';

final class _FakePlayer implements ClassroomPlayer {
  _FakePlayer(VideoPlaybackState initial) : _state = ValueNotifier(initial);

  final ValueNotifier<VideoPlaybackState> _state;

  @override
  ValueListenable<VideoPlaybackState> get state => _state;

  void replace(VideoPlaybackState next) => _state.value = next;

  @override
  Widget buildView() => const SizedBox();

  @override
  Future<void> dispose() async => _state.dispose();

  @override
  Future<void> pause() async {}

  @override
  Future<void> play() async {}

  @override
  Future<void> seekTo(Duration position) async {}

  @override
  Future<void> setRate(double rate) async {}

  @override
  Future<void> setVolume(double volume) async {}

  @override
  Future<void> stopStreaming() async {}
}

void main() {
  testWidgets('控件隐藏（opacity: 0）时不随播放器进度 tick 反复重建控制条', (tester) async {
    final playback = _FakePlayer(
      const VideoPlaybackState(
        isPlaying: true,
        position: Duration(seconds: 1),
        duration: Duration(minutes: 10),
        buffered: Duration(seconds: 10),
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 225,
            child: ClassroomPlayerControls(
              playback: playback,
              live: false,
              rate: 1.0,
              rates: const [1.0, 1.5],
              sourceControl: (
                sources: const [],
                current: null,
                onSwitch: (_) {},
              ),
              onRate: (_) {},
              onPlay: (_) {},
              onToggle: () {},
              onSeek: (_) {},
              onExternal: () {},
              fullscreen: false,
              onFullscreen: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.text('00:01 / 10:00'), findsOneWidget);

    // 超过 3 秒自动隐藏控件。
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 250));
    final opacityFinder = find.descendant(
      of: find.byType(ClassroomPlayerControls),
      matching: find.byType(AnimatedOpacity),
    );
    expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 0);

    // 隐藏期间播放进度 tick 不应重建控制条子树。
    playback.replace(
      const VideoPlaybackState(
        isPlaying: true,
        position: Duration(seconds: 5),
        duration: Duration(minutes: 10),
        buffered: Duration(seconds: 15),
      ),
    );
    await tester.pump();
    expect(find.text('00:05 / 10:00'), findsNothing);
    expect(tester.widget<Slider>(find.byType(Slider)).value, 1000.0);

    // 点击画面重新显示控件后，立即同步到最新进度。
    await tester.tap(find.byType(ClassroomPlayerControls));
    await tester.pump();
    expect(tester.widget<AnimatedOpacity>(opacityFinder).opacity, 1);
    expect(find.text('00:05 / 10:00'), findsOneWidget);
    expect(tester.widget<Slider>(find.byType(Slider)).value, 5000.0);

    await tester.pumpWidget(const SizedBox());
    await playback.dispose();
  });
}
