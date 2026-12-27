import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/lifecycle.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart' show LoadingPlaceholder;
import 'package:ubaa_app/src/ui/features/spoc_classroom/player_controls.dart';
import 'package:ubaa_app/src/ui/features/spoc_classroom/player_page.dart';

import 'fixture.dart';

part 'player_command_cases.dart';
part 'player_test_playback.dart';

Future<void> _pumpPlayer(
  WidgetTester tester,
  ClassroomFixture fixture, {
  VideoPlaybackCapability? playback,
  ClassroomStatus status = ClassroomStatus.replay,
  double width = 420,
  double height = 900,
}) async {
  setViewport(tester, width: width, height: height);
  await pumpClassroom(
    tester,
    ClassroomPlayerPage(
      access: fixture.access(playback: playback),
      courseId: fixture.data.courseId,
      courseTitle: fixture.data.title,
      session: fixture.period(status),
    ),
  );
}

Future<void> _expectDisposed(MemoryVideoPlayback playback) async {
  final previous = playback.state.value;
  await playback.seekTo(const Duration(minutes: 7));
  playback.replaceState(const VideoPlaybackState());
  expect(playback.state.value, same(previous));
}

Finder get _playerBack => find.descendant(
  of: find.byType(ClassroomPlayerPage),
  matching: find.byTooltip('返回'),
);

void main() {
  testWidgets('回放默认打开教师路并开始播放，切换 PPT 路时保持同一位置（不按 time_offset 平移）和倍速', (
    tester,
  ) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback();
    await _pumpPlayer(tester, fixture, playback: capability);

    expect(capability.opens, [(_teacherUrl, Duration.zero)]);
    final teacher = capability.memory.lastPlayback!;
    expect(teacher.state.value.isPlaying, isTrue);

    await tester.tap(find.text('倍速'));
    await tester.pump();
    expect(find.text('1.5×'), findsOneWidget);
    await tester.pumpAndSettle();
    await tapAndSettle(tester, find.text('1.5×'));
    expect(teacher.state.value.rate, 1.5);
    await teacher.seekTo(const Duration(seconds: 30));
    await tester.pump();
    await tapAndSettle(tester, find.text('PPT'));

    const slidesStart = Duration(seconds: 30);
    expect(capability.opens, [
      (_teacherUrl, Duration.zero),
      (_slidesUrl, slidesStart),
    ]);
    final slides = capability.memory.lastPlayback!;
    expect(slides.state.value.position, slidesStart);
    expect(slides.state.value.rate, 1.5);
    expect(slides.state.value.isPlaying, isTrue);
    await _expectDisposed(teacher);
  });

  testWidgets('全屏换源后画面与暂停、播放、进度均使用新句柄', (tester) async {
    final fixture = await ClassroomFixture.load();
    final nextSource = Completer<void>();
    final capability = _RecordingPlayback(
      beforeOpen: (url) async {
        if (url == _slidesUrl) await nextSource.future;
      },
    );
    await _pumpPlayer(tester, fixture, playback: capability);
    final teacher = capability.playbacks.single;
    await tapAndSettle(tester, find.byTooltip('全屏'));
    expect(find.byKey(ValueKey(_teacherUrl)), findsOneWidget);

    await tester.tap(find.text('PPT'));
    await tester.pump();
    expect(find.byKey(ValueKey(_teacherUrl)), findsNothing);
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    nextSource.complete();
    await tester.pumpAndSettle();

    final slides = capability.playbacks.last;
    expect(find.byKey(ValueKey(_slidesUrl)), findsOneWidget);
    await tapAndSettle(tester, find.byTooltip('暂停'));
    expect(slides.state.value.isPlaying, isFalse);
    await tester.tapAt(tester.getRect(find.byType(Slider)).center);
    await tester.pumpAndSettle();
    expect(slides.state.value.position, greaterThan(Duration.zero));
    await tapAndSettle(tester, find.byTooltip('播放').first);
    expect(slides.state.value.isPlaying, isTrue);
    expect(slides.calls, ['播放', '暂停', '跳转', '播放']);
    expect(teacher.calls, ['播放', '释放']);

    await tapAndSettle(tester, find.byTooltip('退出全屏'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byKey(ValueKey(_slidesUrl)), findsOneWidget);
  });

  for (final platform in TargetPlatform.values.where(
    (platform) => const {'android', 'iOS', 'ohos'}.contains(platform.name),
  )) {
    final ohos = platform.name == 'ohos';
    testWidgets('${platform.name} 全屏进入隐藏系统栏并横屏，退出后恢复', (tester) async {
      final calls = <List<Object?>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setEnabledSystemUIMode' ||
              call.method == 'SystemChrome.setEnabledSystemUIOverlays' ||
              call.method == 'SystemChrome.setPreferredOrientations') {
            calls.add([call.method, call.arguments]);
          }
          return null;
        },
      );
      final fixture = await ClassroomFixture.load();
      await _pumpPlayer(
        tester,
        fixture,
        playback: MemoryVideoPlaybackCapability(),
      );

      await tapAndSettle(tester, find.byTooltip('全屏'));
      expect(calls, [
        if (ohos)
          ['SystemChrome.setEnabledSystemUIOverlays', <String>[]]
        else
          [
            'SystemChrome.setEnabledSystemUIMode',
            'SystemUiMode.immersiveSticky',
          ],
        [
          'SystemChrome.setPreferredOrientations',
          [
            'DeviceOrientation.landscapeLeft',
            'DeviceOrientation.landscapeRight',
          ],
        ],
      ]);

      calls.clear();
      await tapAndSettle(tester, find.byTooltip('退出全屏'));
      expect(calls, [
        if (ohos)
          [
            'SystemChrome.setEnabledSystemUIOverlays',
            ['SystemUiOverlay.top', 'SystemUiOverlay.bottom'],
          ]
        else
          ['SystemChrome.setEnabledSystemUIMode', 'SystemUiMode.edgeToEdge'],
        [
          'SystemChrome.setPreferredOrientations',
          ['DeviceOrientation.portraitUp'],
        ],
      ]);
      await tester.pump(const Duration(seconds: 1));
      expect(calls.last, ['SystemChrome.setPreferredOrientations', <String>[]]);
      expect(calls, hasLength(3));
    }, variant: TargetPlatformVariant({platform}));

    if (ohos) {
      testWidgets('OHOS 迟到的全屏进入失败会关闭更多菜单并保留上层公告', (tester) async {
        final landscape = Completer<void>();
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method == 'SystemChrome.setPreferredOrientations' &&
              (call.arguments as List).contains(
                'DeviceOrientation.landscapeLeft',
              )) {
            await landscape.future;
            throw PlatformException(code: '合成横屏设置失败');
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final fixture = await ClassroomFixture.load();
        final capability = _RecordingPlayback();
        await _pumpPlayer(tester, fixture, playback: capability);
        await tapAndSettle(tester, find.byTooltip('全屏'));
        await tapAndSettle(tester, find.byTooltip('更多'));
        expect(find.text('用外部播放器打开'), findsOneWidget);

        final context = tester.element(find.byTooltip('退出全屏'));
        unawaited(
          showDialog<void>(
            context: context,
            builder: (_) => const AlertDialog(title: Text('演示公告')),
          ),
        );
        await tester.pumpAndSettle();

        landscape.complete();
        try {
          await tester.pumpAndSettle();
          expect(find.text('演示公告'), findsOneWidget);
          await tester.binding.handlePopRoute();
          await tester.pumpAndSettle();

          expect(find.byTooltip('退出全屏'), findsNothing);
          expect(find.text('用外部播放器打开', skipOffstage: false), findsNothing);
          expect(find.byTooltip('全屏'), findsOneWidget);
          await tapAndSettle(tester, find.byTooltip('暂停'));
          expect(capability.playbacks.single.calls, ['播放', '暂停']);
        } finally {
          await tester.pump(const Duration(seconds: 1));
        }
      }, variant: TargetPlatformVariant({platform}));

      testWidgets('OHOS 全屏通道未回包时仍可手动退出', (tester) async {
        final calls = <Object?>[];
        final pending = Completer<Object?>();
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          switch (call.method) {
            case 'SystemChrome.setEnabledSystemUIMode':
            case 'SystemChrome.setEnabledSystemUIOverlays':
            case 'SystemChrome.setPreferredOrientations':
              calls.add(call.arguments);
              if (call.arguments case final List args
                  when args.isEmpty &&
                          call.method ==
                              'SystemChrome.setEnabledSystemUIOverlays' ||
                      args.contains('DeviceOrientation.portraitUp')) {
                return pending.future;
              }
          }
          return null;
        });
        final fixture = await ClassroomFixture.load();
        await _pumpPlayer(
          tester,
          fixture,
          playback: MemoryVideoPlaybackCapability(),
        );

        await tapAndSettle(tester, find.byTooltip('全屏'));
        expect(find.byTooltip('退出全屏'), findsOneWidget);
        await tapAndSettle(tester, find.byTooltip('退出全屏'));
        await tester.pump(const Duration(seconds: 1));
        expect(find.byTooltip('全屏'), findsOneWidget);
        expect(calls, [
          <String>[],
          [
            'DeviceOrientation.landscapeLeft',
            'DeviceOrientation.landscapeRight',
          ],
          ['SystemUiOverlay.top', 'SystemUiOverlay.bottom'],
          ['DeviceOrientation.portraitUp'],
          <String>[],
        ]);
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant({platform}));

      testWidgets('OHOS 进入全屏时仅方向失败会恢复两项设置', (tester) async {
        final finishFailure = Completer<void>();
        var failedRequestSent = false;
        var barsHidden = false;
        var landscapeLocked = false;
        final orientations = <List<String>>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          final systemUi =
              call.method == 'SystemChrome.setEnabledSystemUIOverlays';
          if (!systemUi &&
              call.method != 'SystemChrome.setPreferredOrientations') {
            return null;
          }
          final args = List<String>.from(call.arguments as List);
          final fullscreen = systemUi
              ? args.isEmpty
              : args.contains('DeviceOrientation.landscapeLeft');
          if (!failedRequestSent && !systemUi && fullscreen) {
            failedRequestSent = true;
            await finishFailure.future;
            throw PlatformException(code: '合成单项设置失败');
          }
          if (systemUi) {
            barsHidden = fullscreen;
          } else {
            orientations.add(args);
            landscapeLocked = fullscreen;
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        final fixture = await ClassroomFixture.load();
        await _pumpPlayer(
          tester,
          fixture,
          playback: MemoryVideoPlaybackCapability(),
        );
        await tapAndSettle(tester, find.byTooltip('全屏'));
        expect(failedRequestSent, isTrue);
        expect(barsHidden, isTrue);
        expect(landscapeLocked, isFalse);

        finishFailure.complete();
        await tester.pumpAndSettle();
        final restored = (barsHidden, landscapeLocked);
        final fullscreenClosed = find.byTooltip('退出全屏').evaluate().isEmpty;
        await tester.pump(const Duration(seconds: 1));
        if (!fullscreenClosed) {
          await tapAndSettle(tester, find.byTooltip('退出全屏'));
          await tester.pump(const Duration(seconds: 1));
        }
        expect(fullscreenClosed, isTrue);
        expect(restored, (false, false));
        expect(orientations.last, isEmpty);
        expect(tester.takeException(), isNull);
      }, variant: TargetPlatformVariant({platform}));
    }
  }

  testWidgets('后台暂停失败时，当前画面卸载前已停流', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback(
      beforePause: () async => throw const VideoPlaybackException('合成后台暂停失败'),
    );
    await _pumpPlayer(tester, fixture, playback: capability);
    final teacher = capability.playbacks.single;

    tester.hideApp();
    try {
      await tester.idle();
      expect(find.byKey(ValueKey(_teacherUrl)), findsOneWidget);
      expect(teacher.calls, ['播放', '暂停']);
      expect(teacher.streamStops, 1);
      expect(teacher.state.value.isPlaying, isFalse);
    } finally {
      tester.showApp();
    }
    await tester.pumpAndSettle();
    expect(teacher.calls, ['播放', '暂停', '释放']);
    expect(find.text('切换到 PPT'), findsOneWidget);
  });

  testWidgets('首次打开等候期间进入后台，句柄交付后不自动播放', (tester) async {
    final fixture = await ClassroomFixture.load();
    final opening = Completer<void>();
    final capability = _RecordingPlayback(
      beforeOpen: (url) async {
        if (url == _teacherUrl) await opening.future;
      },
    );
    setViewport(tester);
    await pumpClassroom(tester, fixture.view(playback: capability));
    await tester.tap(find.text(fixture.period(ClassroomStatus.replay).title));
    await tester.pump();
    expect(capability.opens.last.$1, _teacherUrl);

    tester.hideApp();
    try {
      opening.complete();
      await tester.pump();
      final playback = capability.playbacks.last;
      expect(playback.url, _teacherUrl);
      expect(playback.calls, isNot(contains('播放')));
      expect(playback.state.value.isPlaying, isFalse);
    } finally {
      tester.showApp();
    }
    await tester.pumpAndSettle();
  });

  testWidgets('全屏后台暂停失败后，切源须等待旧句柄释放', (tester) async {
    final fixture = await ClassroomFixture.load();
    final disposal = Completer<void>();
    int? controlsAtDisposal;
    int? viewsAtDisposal;
    final capability = _RecordingPlayback(
      beforePause: () async {
        if (!disposal.isCompleted) {
          throw const VideoPlaybackException('合成后台暂停失败');
        }
      },
      beforeDispose: () async {
        if (disposal.isCompleted) return;
        controlsAtDisposal = find
            .byType(ClassroomPlayerControls, skipOffstage: false)
            .evaluate()
            .length;
        viewsAtDisposal = find
            .byKey(ValueKey(_teacherUrl), skipOffstage: false)
            .evaluate()
            .length;
        await disposal.future;
      },
    );
    await _pumpPlayer(tester, fixture, playback: capability);
    await tapAndSettle(tester, find.byTooltip('全屏'));
    expect(
      find.byType(ClassroomPlayerControls, skipOffstage: false),
      findsNWidgets(2),
    );
    final teacher = capability.playbacks.single;

    tester.hideApp();
    try {
      await tester.pump();
    } finally {
      tester.showApp();
    }
    await tester.pumpAndSettle();
    expect(find.text('合成后台暂停失败'), findsOneWidget);

    await tester.tap(find.text('切换到 PPT'));
    await tester.pump();
    final openedBeforeDisposal = List.of(capability.opens);
    disposal.complete();
    await tester.pumpAndSettle();

    expect(openedBeforeDisposal, hasLength(1));
    expect(controlsAtDisposal, 0);
    expect(viewsAtDisposal, 0);
    final next = capability.playbacks.last;
    expect(next, isNot(same(teacher)));
    expect(next.url, _slidesUrl);
    await tapAndSettle(tester, find.byTooltip('暂停'));
    expect(next.calls, ['播放', '暂停']);
    expect(teacher.calls, ['播放', '暂停', '释放']);
    await _expectDisposed(teacher.memory);
    await tapAndSettle(tester, find.byTooltip('退出全屏'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('全屏暂停失败后的释放挂起时销毁页面，释放只执行一次且异常留在页内', (tester) async {
    final fixture = await ClassroomFixture.load();
    final disposal = Completer<void>();
    var disposalStarted = false;
    final capability = _RecordingPlayback(
      beforePause: () async => throw const VideoPlaybackException('合成后台暂停失败'),
      beforeDispose: () async {
        if (disposalStarted) return;
        disposalStarted = true;
        await disposal.future;
      },
    );
    await _pumpPlayer(tester, fixture, playback: capability);
    await tapAndSettle(tester, find.byTooltip('全屏'));
    final teacher = capability.playbacks.single;
    tester.hideApp();
    try {
      await tester.pump();
    } finally {
      tester.showApp();
    }
    await tester.pumpAndSettle();
    expect(teacher.calls, ['播放', '暂停', '释放']);
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    disposal.completeError(const VideoPlaybackException('合成释放失败'));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(capability.opens, hasLength(1));
    expect(teacher.calls, ['播放', '暂停', '释放']);
    await _expectDisposed(teacher.memory);
  });

  testWidgets('旧来源的后台暂停迟到失败不影响新句柄', (tester) async {
    final fixture = await ClassroomFixture.load();
    final pause = Completer<void>();
    final capability = _RecordingPlayback(beforePause: () => pause.future);
    await _pumpPlayer(tester, fixture, playback: capability);

    tester.hideApp();
    tester.showApp();
    await tapAndSettle(tester, find.text('PPT'));
    pause.completeError(const VideoPlaybackException('合成旧来源暂停失败'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(ValueKey(_slidesUrl)), findsOneWidget);
    expect(capability.playbacks.last.state.value.isPlaying, isTrue);
  });

  testWidgets('全屏播放失败后仍能切换到同节次的 PPT 路', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback();
    await _pumpPlayer(tester, fixture, playback: capability);
    final teacher = capability.playbacks.single;
    await tapAndSettle(tester, find.byTooltip('全屏'));

    teacher.memory.replaceState(const VideoPlaybackState(error: '合成教师路播放失败'));
    await tester.pumpAndSettle();
    expect(find.text('视频播放失败'), findsOneWidget);
    await tapAndSettle(tester, find.text('切换到 PPT'));
    expect(find.byKey(ValueKey(_slidesUrl)), findsOneWidget);
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    expect(teacher.calls, ['播放', '释放']);
    final slides = capability.playbacks.last;
    await tapAndSettle(tester, find.byTooltip('播放').first);
    expect(slides.state.value.isPlaying, isTrue);
    expect(slides.calls, ['播放']);
    await tapAndSettle(tester, find.byTooltip('退出全屏'));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('暂停期间控件保持显示，恢复播放三秒后隐藏', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    await _pumpPlayer(tester, fixture, playback: capability);
    final playback = capability.lastPlayback!;
    final controls = find.descendant(
      of: find.byType(ClassroomPlayerControls),
      matching: find.byType(AnimatedOpacity),
    );
    double opacity() => tester.widget<AnimatedOpacity>(controls).opacity;

    await playback.pause();
    await tester.pump(const Duration(seconds: 4));
    expect(opacity(), 1);
    await playback.play();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 2999));
    expect(opacity(), 1);
    await tester.pump(const Duration(milliseconds: 1));
    expect(opacity(), 0);
  });

  testWidgets('点击章节、逐字稿和摘要时间链接，按教师时间轴跳转并播放', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    await _pumpPlayer(tester, fixture, playback: capability);
    final playback = capability.lastPlayback!;

    Future<void> checkSeek(Finder control, Duration expected) async {
      await playback.seekTo(const Duration(seconds: 30));
      await playback.pause();
      await tester.pump();
      await tester.ensureVisible(control);
      await tapAndSettle(tester, control);
      expect(playback.state.value.position, expected);
      expect(playback.state.value.isPlaying, isTrue);
    }

    await checkSeek(find.text('课堂介绍'), Duration.zero);
    await tapAndSettle(tester, find.text('逐字稿'));
    await checkSeek(find.text('点击时间点可以跳到相应片段。'), const Duration(seconds: 3));
    await tapAndSettle(tester, find.text('摘要'));
    await tapAndSettle(tester, find.text('如何定位片段？'));
    await checkSeek(find.text('跳到 00:03'), const Duration(seconds: 3));
  });

  testWidgets('点击另一个资料页签时立即取消逐字稿搜索焦点', (tester) async {
    final fixture = await ClassroomFixture.load();
    await _pumpPlayer(
      tester,
      fixture,
      playback: MemoryVideoPlaybackCapability(),
    );
    await tapAndSettle(tester, find.text('逐字稿'));
    final search = find.widgetWithText(TextField, '搜索逐字稿');
    await tester.enterText(search, '。');
    final focus = tester
        .widget<EditableText>(find.byType(EditableText))
        .focusNode;
    expect(focus.hasFocus, isTrue);

    await tester.tap(find.text('摘要'));
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    await tester.pumpAndSettle();
  });

  for (final (description, capability, reason) in [
    ('缺少播放能力', null, '当前平台暂不支持应用内播放'),
    ('播放能力不可用', const UnavailableVideoPlayback(), '当前平台不支持应用内播放'),
  ]) {
    testWidgets('$description时可用外部播放器打开回放', (tester) async {
      final fixture = await ClassroomFixture.load();
      await _pumpPlayer(tester, fixture, playback: capability);

      expect(find.text(reason), findsOneWidget);
      expect(find.byType(ClassroomPlayerControls), findsNothing);
      expect(fixture.externalUrls, isEmpty);
      await tapAndSettle(tester, find.text('用外部播放器打开'));
      expect(fixture.externalUrls, [_teacherUrl]);
    });
  }

  testWidgets('不支持 HLS 时直播只提供外部打开，不创建应用内播放实例', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback(supportsHls: false);
    await _pumpPlayer(
      tester,
      fixture,
      playback: capability,
      status: ClassroomStatus.live,
    );

    expect(find.text('当前平台暂不支持在应用内看直播'), findsOneWidget);
    expect(capability.opens, isEmpty);
    expect(fixture.externalUrls, isEmpty);
    await tapAndSettle(tester, find.text('用外部播放器打开'));
    expect(fixture.externalUrls, [_liveUrl]);
    expect(capability.opens, isEmpty);
  });

  testWidgets('返回节次列表且画面卸载后进入后台，释放不等下一帧', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback();
    setViewport(tester);
    await pumpClassroom(tester, fixture.view(playback: capability));
    final replay = fixture.period(ClassroomStatus.replay);
    await tapAndSettle(tester, find.text(replay.title));
    final playback = capability.playbacks.single;
    expect(playback.state.value.isPlaying, isTrue);

    await tester.tap(_playerBack);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ClassroomPlayerPage, skipOffstage: false), findsNothing);
    expect(
      find.byKey(ValueKey(_teacherUrl), skipOffstage: false),
      findsNothing,
    );
    tester.hideApp();
    try {
      await tester.idle();
      expect(playback.calls, ['播放', '释放']);
      await _expectDisposed(playback.memory);
    } finally {
      tester.showApp();
    }
    await tester.pumpAndSettle();
    expect(find.text(replay.title), findsOneWidget);
    expect(playback.calls, ['播放', '释放']);
  });

  testWidgets('退出时也释放仍在等待开始播放的实例', (tester) async {
    final fixture = await ClassroomFixture.load();
    final play = Completer<void>();
    final capability = _RecordingPlayback(beforePlay: () => play.future);
    setViewport(tester);
    await pumpClassroom(tester, fixture.view(playback: capability));
    await tester.tap(find.text(fixture.period(ClassroomStatus.replay).title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final playback = capability.memory.lastPlayback!;
    expect(playback.state.value.isPlaying, isFalse);

    await tapAndSettle(tester, _playerBack);
    expect(find.byType(ClassroomPlayerPage), findsNothing);
    await _expectDisposed(playback);
    play.complete();
    await tester.pump();
    expect(playback.state.value.isPlaying, isFalse);
  });

  testWidgets('开始播放失败时释放已创建的实例', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = _RecordingPlayback(
      beforePlay: () async => throw const VideoPlaybackException('演示播放失败'),
    );
    await _pumpPlayer(tester, fixture, playback: capability);

    expect(find.text('视频播放失败'), findsOneWidget);
    expect(find.text('演示播放失败'), findsOneWidget);
    final playback = capability.memory.lastPlayback!;
    await _expectDisposed(playback);
  });

  _testPlayerCommands();

  testWidgets('播放错误与标题相同则显示通用失败说明', (tester) async {
    final fixture = await ClassroomFixture.load();
    final capability = MemoryVideoPlaybackCapability();
    await _pumpPlayer(tester, fixture, playback: capability);
    capability.lastPlayback!.replaceState(
      const VideoPlaybackState(error: '视频播放失败'),
    );
    await tester.pumpAndSettle();
    expect(find.text('视频播放失败'), findsOneWidget);
    expect(find.text('请重试，或用外部播放器打开'), findsOneWidget);
  });

  testWidgets('课节读取失败且携带 issueId 时在视频错误遮罩展示错误详情按钮', (tester) async {
    final fixture = await ClassroomFixture.load();
    fixture.readSession = (_, _) async => throw const UiError(
      code: UbaaErrorCode.networkError,
      title: '读取失败',
      message: '无法获取课节信息',
      issueId: 'UBAA-player-1',
    );
    await _pumpPlayer(
      tester,
      fixture,
      playback: MemoryVideoPlaybackCapability(),
    );

    expect(find.text('这节课读取失败'), findsOneWidget);
    expect(find.text('无法获取课节信息'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
  });

  for (final (width, height, sideWidth) in [
    (899.0, 900.0, null),
    (900.0, 900.0, 380.0),
    (874.0, 402.0, 874 * 0.42),
  ]) {
    testWidgets(
      '${width.toInt()}×${height.toInt()} 下资料区${sideWidth == null ? '位于视频下方' : '位于视频右侧'}',
      (tester) async {
        final fixture = await ClassroomFixture.load();
        await _pumpPlayer(
          tester,
          fixture,
          playback: MemoryVideoPlaybackCapability(),
          width: width,
          height: height,
        );

        final video = tester.getRect(find.byType(ClassroomPlayerControls));
        final tabs = tester.getRect(find.byType(TabBar));
        expect(tester.takeException(), isNull);
        if (sideWidth != null) {
          expect(tabs.left, greaterThan(video.right));
          expect(tabs.top, closeTo(video.top, 1));
          expect(tabs.width, closeTo(sideWidth, 1));
        } else {
          expect(tabs.top, greaterThanOrEqualTo(video.bottom));
          expect(tabs.left, closeTo(video.left, 1));
        }
      },
    );
  }

  testWidgets('回放加载中资料区显示加载占位而非空态，全屏按 Esc 退出全屏', (tester) async {
    final fixture = await ClassroomFixture.load();
    final sessionGate = Completer<ReadResult<ClassroomSession>>();
    fixture.readSession = (_, _) => sessionGate.future;
    final capability = MemoryVideoPlaybackCapability();
    setViewport(tester, width: 420, height: 900);
    await tester.pumpWidget(
      MaterialApp(
        home: ClassroomPlayerPage(
          access: fixture.access(playback: capability),
          courseId: fixture.data.courseId,
          courseTitle: fixture.data.title,
          session: fixture.period(ClassroomStatus.replay),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LoadingPlaceholder), findsOneWidget);
    expect(find.text('本节没有课堂资料'), findsNothing);

    final replay = fixture.period(ClassroomStatus.replay);
    sessionGate.complete(
      await ClassroomFixture.demo.session(fixture.data.courseId, replay.subId),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(find.text('章节'), findsOneWidget);

    await tapAndSettle(tester, find.byTooltip('全屏'));
    expect(find.byTooltip('退出全屏'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byTooltip('退出全屏'), findsNothing);
    expect(find.byTooltip('全屏'), findsOneWidget);
  });
}
