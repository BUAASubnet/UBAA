import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueListenable, defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/state_panel.dart' show UiStatePanel;
import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import '../../shared/sync_status.dart' show uiIsTouchPlatformName;
import '../../shared/text.dart' show uiNonBlank;
import '../coursework/spoc_classroom_access.dart'
    show SpocClassroomAccess, ClassroomPlayer, ClassroomPlayerCapability;
import 'classroom_format.dart';
import 'classroom_panels.dart';
import 'player_controls.dart';
import 'player_gestures.dart' show ClassroomPlayerGestures;
import 'recording_study.dart';
import 'slide_export_page.dart' show ClassroomSlideExportPage;
import 'slide_strip.dart';

part 'player_view.dart';

// 两路回放共用同一时间轴：2026-11-26 用真实回放校准，PPT 路比教师路只晚约 2–3 秒，
// PPT 截图时间戳对应 PPT 路自身位置。上游 `time_offset`（PPT 路 -120）不是播放位置的平移量，
// 因此切换画面时保持同一位置，资料面板的时间也直接用于两路。详见协议文档。

/// 课堂播放页：回放（教师 / PPT 切换）或直播（教师 / 学生切换），
/// 以及章节、逐字稿、摘要和 PPT 缩略图条。所有资料按教师路时间轴对齐。
class ClassroomPlayerPage extends StatefulWidget {
  const ClassroomPlayerPage({
    super.key,
    required this.access,
    required this.courseId,
    required this.courseTitle,
    required this.session,
  });
  final SpocClassroomAccess access;
  final String courseId, courseTitle;
  final ClassroomSessionSummary session;

  @override
  State<ClassroomPlayerPage> createState() => _ClassroomPlayerPageState();
}

class _ClassroomPlayerPageState extends State<ClassroomPlayerPage>
    with WidgetsBindingObserver {
  ClassroomSession? _session;
  Object? _sessionError;
  ClassroomPlaybackSource? _source;
  final _playbackView =
      ValueNotifier<({ClassroomPlayer? playback, bool opening, Object? error})>(
        (playback: null, opening: false, error: null),
      );
  ClassroomPlayer? get _playback => _playbackView.value.playback;
  ({ClassroomPlayer playback, int generation})? _pendingPlayback;
  final _attachedPlaybackViews = Map<ClassroomPlayer, int>.identity();
  final _retiringPlaybacks = Set<ClassroomPlayer>.identity();
  Future<Object?>? _releasingPlayback;
  final _rate = ValueNotifier<double>(1);
  final _brightness = ValueNotifier<double>(1);
  bool? _terminalWasPlaying;
  final _teacherPosition = ValueNotifier(Duration.zero);
  ClassroomLoad<ClassroomTranscript>? _transcript;
  ClassroomLoad<ClassroomSummary>? _summary;
  ClassroomLoad<ClassroomSlides>? _slides;
  int _openGeneration = 0;

  ClassroomPlayerCapability? get _capability => widget.access.playback;

  bool get _isLive =>
      (_session?.status ?? widget.session.status) == ClassroomStatus.live;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _loadSession();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _openGeneration++;
    // 全屏路由可能仍在树中，等当前卸载结束再通知它。
    scheduleMicrotask(() {
      _detachPlayback();
      _playbackView.dispose();
    });
    _teacherPosition.dispose();
    _rate.dispose();
    _brightness.dispose();
    _transcript?.dispose();
    _summary?.dispose();
    _slides?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 切到后台就暂停：不在后台继续拉流。
    if (!_isBackground(state)) return;
    final playback = _playback;
    if (playback != null) {
      unawaited(_pauseInBackground(playback, _openGeneration));
    }
    if (_pendingPlayback case final pending?) {
      unawaited(_pauseInBackground(pending.playback, pending.generation));
    }
    for (final retiring in _retiringPlaybacks) {
      unawaited(_pauseInBackground(retiring, null));
    }
  }

  Future<void> _pauseInBackground(
    ClassroomPlayer playback,
    int? generation,
  ) async {
    try {
      await playback.pause();
    } on Object catch (error) {
      if (mounted &&
          generation == _openGeneration &&
          identical(playback, _playback ?? _pendingPlayback?.playback)) {
        _failPlayback(error);
      }
      if (!_retiringPlaybacks.contains(playback)) return;
      try {
        await playback.stopStreaming();
      } on VideoPlaybackException {
        // 页面保留暂停失败的提示，释放流程会收尾。
      }
    }
  }

  void _failPlayback(Object error) {
    _openGeneration++;
    _detachPlayback(error: error);
  }

  Future<Object?>? _detachPlayback({bool opening = false, Object? error}) {
    final visible = _playback;
    final playback = visible ?? _pendingPlayback?.playback;
    visible?.state.removeListener(_onPlaybackState);
    _pendingPlayback = null;
    void updateView() {
      _playbackView.value = (playback: null, opening: opening, error: error);
    }

    if (mounted) {
      setState(updateView);
    } else {
      updateView();
    }
    return playback == null ? null : _releasePlayback(playback);
  }

  void _attachPlaybackView(ClassroomPlayer playback) {
    _attachedPlaybackViews.update(
      playback,
      (count) => count + 1,
      ifAbsent: () => 1,
    );
  }

  void _detachPlaybackView(ClassroomPlayer playback) {
    final count = _attachedPlaybackViews[playback]!;
    if (count == 1) {
      _attachedPlaybackViews.remove(playback);
    } else {
      _attachedPlaybackViews[playback] = count - 1;
    }
  }

  Future<Object?> _releasePlayback(ClassroomPlayer playback) {
    final previous = _releasingPlayback;
    // 等待卸载帧或前一项释放期间，后台事件仍须能暂停这个句柄。
    _retiringPlaybacks.add(playback);
    final task = Future<Object?>.microtask(() async {
      // 普通页或全屏还持有句柄时，等画面与控件卸载。
      if (_attachedPlaybackViews.containsKey(playback)) {
        await WidgetsBinding.instance.endOfFrame;
      }
      await previous;
      _retiringPlaybacks.remove(playback);
      try {
        await playback.dispose();
        return null;
      } on Object catch (error) {
        return error;
      }
    });
    _releasingPlayback = task;
    unawaited(
      task.then((_) {
        if (identical(_releasingPlayback, task)) _releasingPlayback = null;
      }),
    );
    return task;
  }

  static bool _isBackground(AppLifecycleState? state) =>
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.paused ||
      state == AppLifecycleState.detached;

  Future<void> _loadSession() async {
    setState(() {
      _sessionError = null;
      _session = null;
    });
    try {
      final read = await widget.access.service.session(
        widget.courseId,
        widget.session.subId,
      );
      if (!mounted) return;
      final session = read.data;
      final teacher = _teacherSource(session);
      final guid = teacher?.resourceGuid;
      setState(() {
        _session = session;
        if (!_isLiveSession(session) && guid != null) {
          final service = widget.access.service;
          final subId = widget.session.subId;
          _transcript ??= ClassroomLoad(
            () async => (await service.transcript(subId, guid)).data,
          );
          _summary ??= ClassroomLoad(
            () async => (await service.summary(subId, guid)).data,
          );
          _slides ??= ClassroomLoad(
            () async =>
                (await service.slides(widget.courseId, subId, guid)).data,
          )..ensure();
        }
      });
      final first =
          teacher ?? (session.sources.isEmpty ? null : session.sources.first);
      if (first != null) await _open(first, startAt: Duration.zero, play: true);
    } on Object catch (error) {
      if (mounted) setState(() => _sessionError = error);
    }
  }

  static bool _isLiveSession(ClassroomSession s) =>
      s.status == ClassroomStatus.live;

  static ClassroomPlaybackSource? _teacherSource(ClassroomSession s) {
    for (final source in s.sources) {
      if (source.kind == ClassroomPlaybackKind.teacher) return source;
    }
    return null;
  }

  /// 两路共用时间轴（见文件头说明），位置无需换算。
  Duration _toTeacher(Duration streamPos) => streamPos;

  Duration _fromTeacher(Duration teacherPos, ClassroomPlaybackSource source) =>
      teacherPos;

  /// 当前平台不能在应用内播放这一路时给出原因；能播放返回 null。
  String? _unsupportedReason(ClassroomPlaybackSource source) {
    final capability = _capability;
    if (capability == null) return '当前平台暂不支持应用内播放';
    if (!capability.isAvailable) {
      return capability.unavailableReason ?? '当前平台暂不支持应用内播放';
    }
    if (_isLive && !capability.supportsHls) return '当前平台暂不支持在应用内看直播';
    return null;
  }

  Future<void> _open(
    ClassroomPlaybackSource source, {
    required Duration startAt,
    required bool play,
  }) async {
    final generation = ++_openGeneration;
    bool isCurrent() => mounted && generation == _openGeneration;
    final binding = WidgetsBinding.instance;
    _source = source;
    _terminalWasPlaying = null;
    final release = _detachPlayback(
      opening: _unsupportedReason(source) == null,
    );
    try {
      if (release != null) {
        final error = await release;
        if (error != null) throw error;
      }
      while (isCurrent()) {
        final pending = _releasingPlayback;
        if (pending == null) break;
        await pending;
      }
      if (!isCurrent() || !_playbackView.value.opening) return;
      final playback = await _capability!.open(
        Uri.parse(source.url),
        startAt: _isLive ? null : startAt,
      );
      if (!isCurrent()) {
        await _releasePlayback(playback);
        return;
      }
      _pendingPlayback = (playback: playback, generation: generation);
      if (_rate.value != 1 && !_isLive) await playback.setRate(_rate.value);
      if (!isCurrent()) return;
      if (play && !_isBackground(binding.lifecycleState)) {
        await playback.play();
        if (!isCurrent()) return;
        if (_isBackground(binding.lifecycleState)) {
          await _pauseInBackground(playback, generation);
        }
      }
      if (!isCurrent()) return;
      final state = playback.state.value;
      if (state.error case final error?) {
        _failTerminalPlayback(state, error);
        return;
      }
      playback.state.addListener(_onPlaybackState);
      _pendingPlayback = null;
      setState(() {
        _playbackView.value = (playback: playback, opening: false, error: null);
      });
    } on Object catch (error) {
      if (!isCurrent()) return;
      _failPlayback(error);
    }
  }

  void _onPlaybackState() {
    final playback = _playback;
    if (!mounted || playback == null) return;
    final state = playback.state.value;
    _teacherPosition.value = _toTeacher(state.position);
    if (state.error case final error?) _failTerminalPlayback(state, error);
  }

  void _failTerminalPlayback(VideoPlaybackState state, String error) {
    _terminalWasPlaying = state.isPlaying;
    _failPlayback(error);
  }

  Future<void> _switch(ClassroomPlaybackSource next) async {
    if (next == _source) return;
    final playing =
        _playback?.state.value.isPlaying ?? _terminalWasPlaying ?? true;
    final teacherPos = _teacherPosition.value;
    await _open(next, startAt: _fromTeacher(teacherPos, next), play: playing);
  }

  bool _isCurrentPlayback(ClassroomPlayer playback, int generation) =>
      mounted &&
      generation == _openGeneration &&
      identical(playback, _playback);

  Future<void> _runCommand(
    ClassroomPlayer playback,
    Future<void> Function(int generation) command,
  ) async {
    final generation = _openGeneration;
    if (!_isCurrentPlayback(playback, generation)) return;
    try {
      await command(generation);
    } on VideoPlaybackException catch (error) {
      if (!_isCurrentPlayback(playback, generation)) return;
      UbaaFeedback.show(context, error.message, kind: UbaaFeedbackKind.error);
    }
  }

  Future<void> _play(ClassroomPlayer playback, {Duration? startAt}) =>
      _runCommand(playback, (generation) async {
        if (startAt != null) await playback.seekTo(startAt);
        final binding = WidgetsBinding.instance;
        if (!_isCurrentPlayback(playback, generation) ||
            _isBackground(binding.lifecycleState)) {
          return;
        }
        await playback.play();
        if (_isCurrentPlayback(playback, generation) &&
            _isBackground(binding.lifecycleState)) {
          await _pauseInBackground(playback, generation);
        }
      });

  Future<void> _togglePlay(ClassroomPlayer playback) =>
      playback.state.value.isPlaying
      ? _runCommand(playback, (_) => playback.pause())
      : _play(playback);

  Future<void> _seek(ClassroomPlayer playback, Duration position) =>
      _runCommand(playback, (_) => playback.seekTo(position));

  /// 资料面板给出的是教师时间轴位置。
  void _seekTeacher(Duration teacherPos) {
    final playback = _playback, source = _source;
    if (playback == null || source == null || _isLive) return;
    unawaited(_play(playback, startAt: _fromTeacher(teacherPos, source)));
  }

  Future<void> _setRate(ClassroomPlayer playback, double rate) =>
      _runCommand(playback, (generation) async {
        await playback.setRate(rate);
        if (_isCurrentPlayback(playback, generation)) {
          _rate.value = rate;
          setState(() {});
        }
      });

  Future<void> _setTemporaryRate(ClassroomPlayer playback, double? rate) =>
      _runCommand(playback, (_) => playback.setRate(rate ?? _rate.value));

  void _setVolume(ClassroomPlayer playback, double volume) {
    if (_playback != playback) return;
    unawaited(playback.setVolume(volume).catchError((_) {}));
  }

  Future<void> _study(RecordingStudyService study) async {
    final session = _session;
    if (session == null || session.status != ClassroomStatus.replay) return;
    final guid = _teacherSource(session)?.resourceGuid;
    if (guid == null || guid.isEmpty) return;
    _transcript!.ensure();
    _summary!.ensure();
    final position = await showModalBottomSheet<Duration>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => RecordingStudySheet(
        service: study,
        courseId: widget.courseId,
        subId: widget.session.subId,
        resourceGuid: guid,
        title: '${widget.courseTitle} · ${_subtitle()}',
        transcript: _transcript!,
        summary: _summary!,
        canSeek: () => mounted && _playback != null,
      ),
    );
    if (mounted && identical(_session, session) && position != null) {
      _seekTeacher(position);
    }
  }

  Future<void> _openExternally() async {
    final source = _source;
    if (source == null) return;
    try {
      await widget.access.openExternal(Uri.parse(source.url));
    } on Object catch (error) {
      if (!mounted) return;
      UbaaFeedback.show(
        context,
        error is VideoPlaybackException ? error.message : '无法使用外部播放器打开视频',
        kind: UbaaFeedbackKind.error,
      );
    }
  }

  Future<void> _fullscreen() async {
    if (_playback == null) return;
    await Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder<void>(
        opaque: true,
        pageBuilder: (_, _, _) => _FullscreenPlayer(
          content: ListenableBuilder(
            listenable: Listenable.merge([_playbackView, _rate]),
            builder: (viewContext, _) => mounted
                ? _videoContent(fullscreen: true)
                : Center(
                    child: BackButton(
                      color: Colors.white,
                      onPressed: () => Navigator.of(
                        viewContext,
                        rootNavigator: true,
                      ).maybePop(),
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _controlsFor(ClassroomPlayer playback, {required bool fullscreen}) =>
      ClassroomPlayerControls(
        playback: playback,
        live: _isLive,
        rate: _rate.value,
        rates: _capability?.supportedRates ?? const [1],
        sourceControl: (
          sources: _session?.sources ?? const [],
          current: _source,
          onSwitch: _switch,
        ),
        onRate: (rate) => _setRate(playback, rate),
        onPlay: (position) => _play(playback, startAt: position),
        onToggle: () => _togglePlay(playback),
        onSeek: (position) => _seek(playback, position),
        onExternal: _openExternally,
        fullscreen: fullscreen,
        onFullscreen: fullscreen
            ? () => Navigator.of(context, rootNavigator: true).maybePop()
            : _fullscreen,
        gestures: ClassroomPlayerGestures(
          brightness: _brightness,
          onBrightness: (value) => _brightness.value = value,
          onVolume: (value) => _setVolume(playback, value),
          onTemporaryRate: (rate) => _setTemporaryRate(playback, rate),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Navigator.of(context).maybePop(),
          icon: const Icon(Icons.arrow_back),
        ),
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.courseTitle,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium,
            ),
            Text(
              _subtitle(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontSize: 13.5,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (widget.access.study case final study?
              when _session?.status == ClassroomStatus.replay &&
                  _transcript != null)
            IconButton(
              tooltip: '课堂问答',
              onPressed: () => _study(study),
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
          if (!_isLive && widget.access.exportSlides != null && _slides != null)
            _exportAction(_slides!, widget.access.exportSlides!),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          // 宽屏，或手机横屏（宽明显大于高）时左右排布，避免 16:9 画面超出屏幕高度。
          final wide =
              constraints.maxWidth >= 900 ||
              constraints.maxWidth > constraints.maxHeight * 1.2;
          final sideWidth = constraints.maxWidth >= 900
              ? 380.0
              : constraints.maxWidth * .42;
          final video = _videoArea();
          final strip = _slides == null
              ? const SizedBox.shrink()
              : ClassroomSlideStrip(
                  load: _slides!,
                  position: _teacherPosition,
                  onSeek: _seekTeacher,
                );
          if (_isLive || _sessionError != null) {
            return ListView(
              children: [video, if (_sessionError == null) _liveInfo(theme)],
            );
          }
          final tabs = _tabs();
          if (wide) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: Column(children: [video, strip]),
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  color: theme.colorScheme.outlineVariant,
                ),
                SizedBox(width: sideWidth, child: tabs),
              ],
            );
          }
          return Column(
            children: [
              video,
              strip,
              Expanded(child: tabs),
            ],
          );
        },
      ),
    );
  }

  Widget _exportAction(
    ClassroomLoad<ClassroomSlides> load,
    Future<ClassroomSlideExportSession> Function(
      List<ClassroomSlide>, {
      void Function(ClassroomSlideExportProgress progress)? onProgress,
    })
    prepareExport,
  ) => ValueListenableBuilder(
    valueListenable: load.state,
    builder: (context, snapshot, _) {
      final slides = snapshot.data?.slides ?? const <ClassroomSlide>[];
      if (slides.isEmpty) return const SizedBox.shrink();
      return IconButton(
        tooltip: '导出 PPT',
        icon: const Icon(Icons.picture_as_pdf_outlined),
        onPressed: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ClassroomSlideExportPage(
              courseTitle: widget.courseTitle,
              sessionTitle: _session?.title ?? widget.session.title,
              slides: slides,
              prepareExport: prepareExport,
            ),
          ),
        ),
      );
    },
  );

  String _subtitle() {
    final s = widget.session;
    final start = sessionStart(s);
    return [
      '${start.month}/${start.day} ${weekdayLabel(start)}',
      sessionPeriodLabel(s),
      ?uiNonBlank(s.room),
    ].join(' · ');
  }

  Widget _videoContent({required bool fullscreen}) {
    final source = _source;
    final view = _playbackView.value;
    Widget child;
    if (_sessionError != null) {
      final error = _sessionError is UiError ? _sessionError as UiError : null;
      child = _VideoMessage(
        icon: Icons.cloud_off,
        title: '这节课读取失败',
        detail: error?.message ?? '请稍后重试',
        primary: ('重试', _loadSession),
      );
    } else if (_session == null || view.opening) {
      child = const Center(
        child: CircularProgressIndicator(color: Colors.white70),
      );
    } else if (source == null) {
      child = _VideoMessage(
        icon: Icons.videocam_off_outlined,
        title: _isLive ? '直播暂时没有画面' : '这节课没有可播放的视频',
        detail: '稍后刷新再试',
        primary: ('刷新', _loadSession),
      );
    } else if (_unsupportedReason(source) case final reason?) {
      child = _VideoMessage(
        icon: Icons.open_in_new,
        title: reason,
        detail: '可以用系统里的播放器打开',
        primary: ('用外部播放器打开', _openExternally),
      );
    } else if (view.error != null) {
      child = _VideoMessage(
        icon: Icons.error_outline,
        title: '视频播放失败',
        detail: _failureDetail(view.error),
        primary: (
          '重试',
          () => _open(
            source,
            startAt: _fromTeacher(_teacherPosition.value, source),
            play: true,
          ),
        ),
        alternatives: [
          ('用外部播放器打开', _openExternally),
          for (final alternative in _session!.sources)
            if (alternative != source &&
                _unsupportedReason(alternative) == null)
              (
                '切换到 ${playbackSourceLabel(alternative.kind)}',
                () => _switch(alternative),
              ),
        ],
      );
    } else {
      final playback = view.playback!;
      final controls = _controlsFor(playback, fullscreen: fullscreen);
      return _PlaybackView(
        playback: playback,
        brightness: _brightness,
        controls: fullscreen ? SafeArea(child: controls) : controls,
        onAttach: _attachPlaybackView,
        onDetach: _detachPlaybackView,
      );
    }
    return fullscreen
        ? Stack(
            fit: StackFit.expand,
            children: [
              child,
              SafeArea(
                child: Align(
                  alignment: Alignment.topRight,
                  child: IconButton(
                    tooltip: '退出全屏',
                    color: Colors.white,
                    icon: const Icon(Icons.fullscreen_exit),
                    onPressed: () =>
                        Navigator.of(context, rootNavigator: true).maybePop(),
                  ),
                ),
              ),
            ],
          )
        : child;
  }

  Widget _videoArea() {
    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.space): _TogglePlayIntent(),
        SingleActivator(LogicalKeyboardKey.arrowLeft): _SeekByIntent(-10),
        SingleActivator(LogicalKeyboardKey.arrowRight): _SeekByIntent(10),
      },
      child: Actions(
        actions: {
          _TogglePlayIntent: CallbackAction<_TogglePlayIntent>(
            onInvoke: (_) {
              final p = _playback;
              if (p == null) return null;
              unawaited(_togglePlay(p));
              return null;
            },
          ),
          _SeekByIntent: CallbackAction<_SeekByIntent>(
            onInvoke: (intent) {
              final p = _playback;
              if (p == null || _isLive) return null;
              final next =
                  p.state.value.position + Duration(seconds: intent.seconds);
              unawaited(_seek(p, next.isNegative ? Duration.zero : next));
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: ColoredBox(
              color: Colors.black,
              child: _videoContent(fullscreen: false),
            ),
          ),
        ),
      ),
    );
  }

  /// 失败说明：与标题相同的通用文案不重复显示。
  String _failureDetail(Object? error) {
    final message = switch (error) {
      final String message => message,
      final VideoPlaybackException e => e.message,
      final UiError e => e.message,
      _ => null,
    };
    return message == null || message == '视频播放失败' ? '请重试，或用外部播放器打开' : message;
  }

  Widget _liveInfo(ThemeData theme) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          widget.session.title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          [
            sessionTimeRange(widget.session),
            ?uiNonBlank(widget.session.room),
            ?uiNonBlank(widget.session.lecturer),
          ].join(' · '),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 12),
        Text(
          '直播结束后，回放、逐字稿和摘要一般会在课后陆续生成。',
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    ),
  );

  Widget _tabs() {
    final transcript = _transcript, summary = _summary;
    if (transcript == null || summary == null) {
      return const UiStatePanel(
        compact: true,
        icon: Icons.notes_outlined,
        title: '本节没有课堂资料',
        detail: '没有教师路视频时，章节、逐字稿和摘要不可用',
      );
    }
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          TabBar(
            // 换页签时收起逐字稿搜索的键盘与输入法候选条。
            onTap: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            tabs: [
              Tab(text: '章节'),
              Tab(text: '逐字稿'),
              Tab(text: '摘要'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                ClassroomChaptersPanel(
                  load: summary,
                  position: _teacherPosition,
                  onSeek: _seekTeacher,
                ),
                ClassroomTranscriptPanel(
                  load: transcript,
                  position: _teacherPosition,
                  onSeek: _seekTeacher,
                ),
                ClassroomSummaryPanel(load: summary, onSeek: _seekTeacher),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _TogglePlayIntent extends Intent {
  const _TogglePlayIntent();
}

class _SeekByIntent extends Intent {
  const _SeekByIntent(this.seconds);
  final int seconds;
}

/// 登记画面和控件对播放器句柄的引用，画面按视频自身宽高比显示。
/// 全屏：黑底，移动端横屏沉浸，退出时恢复方向与系统栏。
class _FullscreenPlayer extends StatefulWidget {
  const _FullscreenPlayer({required this.content});
  final Widget content;

  @override
  State<_FullscreenPlayer> createState() => _FullscreenPlayerState();
}

class _FullscreenPlayerState extends State<_FullscreenPlayer> {
  /// 每次进入全屏递增；退出时延迟解除方向锁前核对，避免覆盖紧接着的再次全屏。
  static int _session = 0;
  late final int _generation;
  final _menuNavigator = GlobalKey<NavigatorState>();

  bool get _mobile => uiIsTouchPlatformName(defaultTargetPlatform.name);
  bool get _ohos => defaultTargetPlatform.name == 'ohos';

  Future<void> _setSystemUi({required bool fullscreen}) {
    // OHOS 的模式通道成功时不回包，manual 走有回包的 overlay 通道。
    return _ohos
        ? SystemChrome.setEnabledSystemUIMode(
            SystemUiMode.manual,
            overlays: fullscreen ? const [] : SystemUiOverlay.values,
          )
        : SystemChrome.setEnabledSystemUIMode(
            fullscreen ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
          );
  }

  void _request(Future<void> request, {VoidCallback? onFailure}) {
    // 各请求独立完成，方向恢复无需等待其他通道回包。
    if (!_ohos) return;
    unawaited(
      request.catchError((Object error) {
        debugPrint('全屏系统栏或方向设置失败：${error.runtimeType}');
        if (_generation == _session) onFailure?.call();
      }),
    );
  }

  void _exitAfterFailure() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) {
      // 移除本次全屏路由，交给退出流程恢复两项系统设置。
      Navigator.of(context).removeRoute(route);
    }
  }

  void _restore(Future<void> Function() request, {bool Function()? canRetry}) {
    _request(
      request(),
      onFailure: () {
        if (canRetry?.call() ?? true) _request(request());
      },
    );
  }

  @override
  void initState() {
    super.initState();
    _generation = ++_session;
    if (_mobile) {
      _request(_setSystemUi(fullscreen: true), onFailure: _exitAfterFailure);
      _request(
        SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]),
        onFailure: _exitAfterFailure,
      );
    }
  }

  @override
  void dispose() {
    if (_mobile && (!_ohos || _generation == _session)) {
      _restore(() => _setSystemUi(fullscreen: false));
      // 先转回竖屏，再解除锁定，让方向重新跟随设备姿态。
      var unlocking = false;
      _restore(
        () => SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
        ]),
        canRetry: () => !unlocking,
      );
      final session = _session;
      Future<void>.delayed(const Duration(seconds: 1), () {
        if (session == _session) {
          unlocking = true;
          _restore(() => SystemChrome.setPreferredOrientations(const []));
        }
      });
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Colors.black,
    // OHOS 进入失败可直接移除全屏路由，菜单随全屏子树一起卸载。
    body: _ohos
        ? NavigatorPopHandler<void>(
            onPopWithResult: (_) => _menuNavigator.currentState?.maybePop(),
            child: Navigator(
              key: _menuNavigator,
              onGenerateRoute: (settings) => PageRouteBuilder<void>(
                settings: settings,
                pageBuilder: (_, _, _) => widget.content,
              ),
            ),
          )
        : widget.content,
  );
}

/// 便于测试替换：页面用到的位置流。
typedef ClassroomPosition = ValueListenable<Duration>;
