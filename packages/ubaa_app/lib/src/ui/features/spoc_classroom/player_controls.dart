import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../shared/sync_status.dart' show uiIsTouchPlatform;
import '../coursework/spoc_classroom_access.dart' show ClassroomPlayer;
import 'classroom_format.dart' show mediaClock, playbackSourceLabel;
import 'player_gestures.dart';

/// 平台无关的播放控件：叠在画面上，播放中 3 秒无操作自动淡出，点画面切换显示，
/// 并支持滑动调节进度/亮度/音量及右侧长按倍速播放。
class ClassroomPlayerControls extends StatefulWidget {
  const ClassroomPlayerControls({
    super.key,
    required this.playback,
    required this.live,
    required this.rate,
    required this.rates,
    required this.sourceControl,
    required this.onRate,
    required this.onPlay,
    required this.onToggle,
    required this.onSeek,
    required this.onExternal,
    required this.fullscreen,
    required this.onFullscreen,
    this.title,
    this.gestures,
  });
  final ClassroomPlayer playback;
  final bool live, fullscreen;
  final String? title;
  final double rate;
  final List<double> rates;
  final ClassroomSourceControl sourceControl;
  final void Function(double) onRate;
  final void Function(Duration?) onPlay;
  final void Function(Duration) onSeek;
  final VoidCallback onToggle, onExternal, onFullscreen;
  final ClassroomPlayerGestures? gestures;

  @override
  State<ClassroomPlayerControls> createState() =>
      _ClassroomPlayerControlsState();
}

class _ClassroomPlayerControlsState extends State<ClassroomPlayerControls> {
  var _visible = true;
  Timer? _hide;
  double? _dragMs;
  double? _gestureSeekMs, _gestureStartMs;
  PlayerDragKind? _verticalKind;
  double? _verticalValue, _boostRate;
  double _lastNonZeroVolume = 1.0;
  bool _wasPlaying = false;
  bool _wasBuffering = false;
  bool _hadDuration = false;
  bool _wasCompleted = false;
  VideoPlaybackState? _lastVisibleState;

  void _syncStateFlags(VideoPlaybackState state) {
    _wasPlaying = state.isPlaying;
    _wasBuffering = state.isBuffering;
    _hadDuration = state.duration > Duration.zero;
    _wasCompleted = state.isCompleted;
  }

  @override
  void initState() {
    super.initState();
    _syncStateFlags(widget.playback.state.value);
    widget.playback.state.addListener(_onState);
    _bump();
  }

  @override
  void didUpdateWidget(ClassroomPlayerControls old) {
    super.didUpdateWidget(old);
    if (old.playback != widget.playback) {
      if (_boostRate != null) {
        _boostRate = null;
        old.gestures?.onTemporaryRate(null);
      }
      old.playback.state.removeListener(_onState);
      widget.playback.state.addListener(_onState);
      _lastVisibleState = null;
      _syncStateFlags(widget.playback.state.value);
    }
  }

  @override
  void dispose() {
    if (_boostRate != null) widget.gestures?.onTemporaryRate(null);
    widget.playback.state.removeListener(_onState);
    _hide?.cancel();
    super.dispose();
  }

  /// 从暂停恢复播放（例如点章节跳转）时重新计时，控件随后自动淡出；
  /// 仅当播放、缓冲或是否有总时长等影响外层控制条可见性的状态改变时触发重建。
  void _onState() {
    final state = widget.playback.state.value;
    final playing = state.isPlaying;
    final buffering = state.isBuffering;
    final hasDuration = state.duration > Duration.zero;
    final completed = state.isCompleted;
    final changed =
        playing != _wasPlaying ||
        buffering != _wasBuffering ||
        hasDuration != _hadDuration ||
        completed != _wasCompleted;
    if (playing && !_wasPlaying && mounted) _bump();
    _syncStateFlags(state);
    if (changed && mounted) setState(() {});
  }

  void _bump() {
    _hide?.cancel();
    if (!_visible) setState(() => _visible = true);
    _hide = Timer(const Duration(seconds: 3), () {
      if (!mounted) return;
      final state = widget.playback.state.value;
      if (state.isPlaying && _dragMs == null && _gestureSeekMs == null) {
        setState(() => _visible = false);
      }
    });
  }

  void _toggleVisible() {
    if (_visible) {
      _hide?.cancel();
      setState(() => _visible = false);
    } else {
      _bump();
    }
  }

  void _startSeek(DragStartDetails _, VideoPlaybackState state) {
    _hide?.cancel();
    final ms = state.position.inMilliseconds
        .toDouble()
        .clamp(0.0, state.duration.inMilliseconds.toDouble())
        .toDouble();
    setState(() {
      _gestureStartMs = ms;
      _gestureSeekMs = ms;
    });
  }

  void _updateSeek(DragUpdateDetails d, double width, VideoPlaybackState s) {
    final base = _gestureSeekMs;
    if (base == null || width <= 0) return;
    final durationMs = s.duration.inMilliseconds.toDouble();
    if (durationMs <= 0) return;
    final span = math.min(durationMs, 90000.0);
    final next = (base + (d.delta.dx / width) * span)
        .clamp(0.0, durationMs)
        .toDouble();
    setState(() => _gestureSeekMs = next);
  }

  void _endSeek() {
    final target = _gestureSeekMs;
    if (target == null && _gestureStartMs == null) return;
    setState(() {
      _gestureSeekMs = null;
      _gestureStartMs = null;
    });
    if (target != null) widget.onSeek(Duration(milliseconds: target.round()));
    _bump();
  }

  void _cancelSeek() {
    if (_gestureSeekMs == null && _gestureStartMs == null) return;
    setState(() {
      _gestureSeekMs = null;
      _gestureStartMs = null;
    });
    _bump();
  }

  void _startVertical(DragStartDetails d, double w, VideoPlaybackState s) {
    final gestures = widget.gestures;
    if (gestures == null || w <= 0) return;
    final kind = d.localPosition.dx < w / 2
        ? PlayerDragKind.brightness
        : PlayerDragKind.volume;
    final initial = kind == PlayerDragKind.brightness
        ? gestures.brightness.value
        : s.volume;
    setState(() {
      _verticalKind = kind;
      _verticalValue = initial.clamp(0.0, 1.0).toDouble();
    });
  }

  void _updateVertical(DragUpdateDetails d, double h) {
    final gestures = widget.gestures, kind = _verticalKind;
    final current = _verticalValue;
    if (gestures == null || kind == null || current == null || h <= 0) return;
    final next = (current - d.delta.dy / (h * 0.7)).clamp(0.0, 1.0).toDouble();
    setState(() => _verticalValue = next);
    if (kind == PlayerDragKind.brightness) {
      gestures.onBrightness(next);
    } else {
      gestures.onVolume(next);
    }
  }

  void _endVertical() {
    if (_verticalKind == null && _verticalValue == null) return;
    setState(() {
      _verticalKind = null;
      _verticalValue = null;
    });
  }

  void _startBoost(LongPressStartDetails d, double width) {
    final gestures = widget.gestures;
    if (gestures == null || d.localPosition.dx < width / 2) return;
    final target = computeBoostRate(widget.rate, widget.rates);
    if ((target - widget.rate).abs() < 0.001) return;
    setState(() => _boostRate = target);
    gestures.onTemporaryRate(target);
  }

  void _endBoost() {
    if (_boostRate == null) return;
    setState(() => _boostRate = null);
    widget.gestures?.onTemporaryRate(null);
  }

  static String _rateLabel(double r) =>
      '${r == r.roundToDouble() ? r.toStringAsFixed(1) : r.toString()}×';

  @override
  Widget build(BuildContext context) {
    final state = widget.playback.state.value;
    final showAll = _visible || !state.isPlaying;
    final isTouch = uiIsTouchPlatform(context);
    final allowSeek = !widget.live && state.duration > Duration.zero;
    final hasGestures = widget.gestures != null;
    final allowVertical = isTouch && hasGestures;
    final allowBoost = hasGestures && !widget.live && widget.rates.length > 1;
    return MouseRegion(
      onHover: (_) => _bump(),
      child: LayoutBuilder(
        builder: (context, box) => Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                // 不注册双击：双击识别会让控件内所有按钮延迟约 300 毫秒才响应。
                onTap: _toggleVisible,
                onHorizontalDragStart: allowSeek
                    ? (d) => _startSeek(d, widget.playback.state.value)
                    : null,
                onHorizontalDragUpdate: allowSeek
                    ? (d) => _updateSeek(
                        d,
                        box.maxWidth,
                        widget.playback.state.value,
                      )
                    : null,
                onHorizontalDragEnd: allowSeek ? (_) => _endSeek() : null,
                onHorizontalDragCancel: allowSeek ? _cancelSeek : null,
                onVerticalDragStart: allowVertical
                    ? (d) => _startVertical(
                        d,
                        box.maxWidth,
                        widget.playback.state.value,
                      )
                    : null,
                onVerticalDragUpdate: allowVertical
                    ? (d) => _updateVertical(d, box.maxHeight)
                    : null,
                onVerticalDragEnd: allowVertical ? (_) => _endVertical() : null,
                onVerticalDragCancel: allowVertical ? _endVertical : null,
                onLongPressStart: allowBoost
                    ? (d) => _startBoost(d, box.maxWidth)
                    : null,
                onLongPressEnd: allowBoost ? (_) => _endBoost() : null,
                onLongPressCancel: allowBoost ? _endBoost : null,
              ),
            ),
            if (state.isBuffering) _bufferingIndicator(),
            _overlayControls(
              context,
              state,
              showAll,
              isTouch: isTouch,
              width: box.maxWidth,
            ),
            if (_boostRate case final boost?)
              PlayerBoostHud(label: _rateLabel(boost)),
            if (_gestureSeekMs case final targetMs?
                when state.duration > Duration.zero)
              PlayerSeekHud(
                target: Duration(milliseconds: targetMs.round()),
                duration: state.duration,
                delta: Duration(
                  milliseconds: (targetMs - (_gestureStartMs ?? targetMs))
                      .round(),
                ),
              )
            else if (_verticalKind case final kind?)
              if (_verticalValue case final value?)
                PlayerMeterHud(kind: kind, value: value),
          ],
        ),
      ),
    );
  }

  Widget _bufferingIndicator() => const Center(
    child: IgnorePointer(
      child: SizedBox(
        width: 36,
        height: 36,
        child: CircularProgressIndicator(color: Colors.white70, strokeWidth: 3),
      ),
    ),
  );

  Widget _overlayControls(
    BuildContext context,
    VideoPlaybackState state,
    bool showAll, {
    required bool isTouch,
    required double width,
  }) => IgnorePointer(
    ignoring: !showAll,
    child: AnimatedOpacity(
      opacity: showAll ? 1 : 0,
      duration: const Duration(milliseconds: 200),
      child: Stack(
        fit: StackFit.expand,
        children: [
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: [0, .25, .6, 1],
                  colors: [
                    Color(0x66000000),
                    Color(0x00000000),
                    Color(0x00000000),
                    Color(0x99000000),
                  ],
                ),
              ),
            ),
          ),
          if (!state.isPlaying && !state.isBuffering)
            Center(
              child: IconButton.filled(
                tooltip: '播放',
                iconSize: 40,
                style: IconButton.styleFrom(
                  backgroundColor: Colors.black45,
                  foregroundColor: Colors.white,
                ),
                onPressed: () {
                  widget.onPlay(state.isCompleted ? Duration.zero : null);
                  _bump();
                },
                icon: Icon(
                  state.isCompleted ? Icons.replay : Icons.play_arrow_rounded,
                ),
              ),
            ),
          Positioned(left: 0, right: 0, top: 0, child: _topBar(context)),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: showAll
                ? ValueListenableBuilder<VideoPlaybackState>(
                    valueListenable: widget.playback.state,
                    builder: (context, liveState, _) {
                      _lastVisibleState = liveState;
                      return _bottomBar(
                        context,
                        liveState,
                        isTouch: isTouch,
                        width: width,
                      );
                    },
                  )
                : _bottomBar(
                    context,
                    _lastVisibleState ?? state,
                    isTouch: isTouch,
                    width: width,
                  ),
          ),
        ],
      ),
    ),
  );

  Widget _topBar(BuildContext context) {
    final switchable = widget.sourceControl.sources.length > 1;
    final title = widget.title;
    final showTitle = widget.fullscreen && title != null && title.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 0),
      child: Row(
        children: [
          if (widget.fullscreen)
            IconButton(
              tooltip: '返回',
              color: Colors.white,
              onPressed: widget.onFullscreen,
              icon: const Icon(Icons.arrow_back),
            ),
          if (showTitle) ...[
            const SizedBox(width: 4),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (widget.live) const _LivePill(),
          if (!showTitle) const Spacer(),
          if (switchable)
            _SourceSwitch(
              sources: widget.sourceControl.sources,
              current: widget.sourceControl.current,
              label: playbackSourceLabel,
              onSwitch: (s) {
                widget.sourceControl.onSwitch(s);
                _bump();
              },
            ),
          PopupMenuButton<String>(
            tooltip: '更多',
            iconColor: Colors.white,
            onOpened: _hide?.cancel,
            onCanceled: _bump,
            onSelected: (value) {
              if (value == 'external') widget.onExternal();
              _bump();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(
                value: 'external',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.open_in_new),
                  title: Text('用外部播放器打开'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _bottomBar(
    BuildContext context,
    VideoPlaybackState state, {
    required bool isTouch,
    required double width,
  }) {
    final theme = Theme.of(context);
    final text = theme.textTheme.bodyMedium?.copyWith(
      fontSize: 13.5,
      color: Colors.white,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final durationMs = state.duration.inMilliseconds.toDouble();
    final activeMs = _gestureSeekMs ?? _dragMs;
    final positionMs = (activeMs ?? state.position.inMilliseconds.toDouble())
        .clamp(0, durationMs > 0 ? durationMs : 0)
        .toDouble();
    final bufferedMs = state.buffered.inMilliseconds
        .toDouble()
        .clamp(0, durationMs > 0 ? durationMs : 0)
        .toDouble();
    final volume = state.volume.clamp(0.0, 1.0).toDouble();
    if (volume > 0.001) _lastNonZeroVolume = volume;
    final muted = volume <= 0.001;
    final showDesktopVolume = !isTouch && widget.gestures != null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.live && durationMs > 0)
            _slider(context, durationMs, positionMs, bufferedMs),
          Row(
            children: [
              IconButton(
                tooltip: state.isPlaying ? '暂停' : '播放',
                color: Colors.white,
                onPressed: () {
                  widget.onToggle();
                  _bump();
                },
                icon: Icon(
                  state.isPlaying
                      ? Icons.pause_rounded
                      : Icons.play_arrow_rounded,
                ),
              ),
              if (!widget.live)
                Text(
                  '${mediaClock(Duration(milliseconds: positionMs.round()))} / ${mediaClock(state.duration)}',
                  style: text,
                ),
              const Spacer(),
              if (showDesktopVolume) ...[
                IconButton(
                  tooltip: muted ? '取消静音' : '静音',
                  color: Colors.white,
                  onPressed: () {
                    widget.gestures!.onVolume(muted ? _lastNonZeroVolume : 0.0);
                    _bump();
                  },
                  icon: Icon(
                    muted
                        ? Icons.volume_off_rounded
                        : volume < 0.5
                        ? Icons.volume_down_rounded
                        : Icons.volume_up_rounded,
                  ),
                ),
                if (width >= 420)
                  SizedBox(
                    width: 72,
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 2.5,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 5,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 12,
                        ),
                        activeTrackColor: Colors.white,
                        inactiveTrackColor: Colors.white30,
                        thumbColor: Colors.white,
                      ),
                      child: Slider(
                        value: volume,
                        onChangeStart: (_) => _hide?.cancel(),
                        onChanged: (v) => widget.gestures!.onVolume(v),
                        onChangeEnd: (_) => _bump(),
                      ),
                    ),
                  ),
              ],
              if (!widget.live && widget.rates.length > 1)
                _ratePicker(context, text),
              IconButton(
                tooltip: widget.fullscreen ? '退出全屏' : '全屏',
                color: Colors.white,
                onPressed: widget.onFullscreen,
                icon: Icon(
                  widget.fullscreen ? Icons.fullscreen_exit : Icons.fullscreen,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _slider(
    BuildContext context,
    double durationMs,
    double positionMs,
    double bufferedMs,
  ) => SliderTheme(
    data: SliderTheme.of(context).copyWith(
      trackHeight: 3,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
      activeTrackColor: Theme.of(context).colorScheme.primary,
      inactiveTrackColor: Colors.white24,
      secondaryActiveTrackColor: Colors.white54,
      thumbColor: Colors.white,
    ),
    child: Slider(
      value: positionMs,
      secondaryTrackValue: bufferedMs,
      max: durationMs,
      onChangeStart: (v) {
        _hide?.cancel();
        setState(() => _dragMs = v);
      },
      onChanged: (v) => setState(() => _dragMs = v),
      onChangeEnd: (v) {
        widget.onSeek(Duration(milliseconds: v.round()));
        setState(() => _dragMs = null);
        _bump();
      },
    ),
  );

  Widget _ratePicker(BuildContext context, TextStyle? text) {
    final scheme = Theme.of(context).colorScheme;
    return PopupMenuButton<double>(
      tooltip: '倍速',
      onOpened: _hide?.cancel,
      onCanceled: _bump,
      initialValue: widget.rate,
      onSelected: (r) {
        widget.onRate(r);
        _bump();
      },
      itemBuilder: (_) => [
        for (final r in widget.rates)
          PopupMenuItem(
            value: r,
            child: Row(
              children: [
                Icon(
                  Icons.check,
                  size: 18,
                  color: (r - widget.rate).abs() < 0.001
                      ? scheme.primary
                      : Colors.transparent,
                ),
                const SizedBox(width: 8),
                Text(
                  _rateLabel(r),
                  style: (r - widget.rate).abs() < 0.001
                      ? TextStyle(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        )
                      : null,
                ),
              ],
            ),
          ),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Text(
          widget.rate == 1 ? '倍速' : _rateLabel(widget.rate),
          style: text,
        ),
      ),
    );
  }
}

class _LivePill extends StatelessWidget {
  const _LivePill();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.error,
      borderRadius: BorderRadius.circular(6),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.sensors, size: 15, color: Colors.white),
        const SizedBox(width: 4),
        Text(
          '直播中',
          style: Theme.of(
            context,
          ).textTheme.labelLarge?.copyWith(fontSize: 13, color: Colors.white),
        ),
      ],
    ),
  );
}

/// 画面切换：两路时用分段按钮（教师 / PPT，教师 / 学生）。
class _SourceSwitch extends StatelessWidget {
  const _SourceSwitch({
    required this.sources,
    required this.current,
    required this.label,
    required this.onSwitch,
  });
  final List<ClassroomPlaybackSource> sources;
  final ClassroomPlaybackSource? current;
  final String Function(ClassroomPlaybackKind) label;
  final void Function(ClassroomPlaybackSource) onSwitch;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme.labelLarge?.copyWith(fontSize: 13);
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.black45,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final s in sources)
            Semantics(
              button: true,
              selected: s == current,
              label: '切换到${label(s.kind)}画面',
              child: InkWell(
                borderRadius: BorderRadius.circular(6),
                onTap: s == current ? null : () => onSwitch(s),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: s == current ? Colors.white : Colors.transparent,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    label(s.kind),
                    style: text?.copyWith(
                      color: s == current ? Colors.black87 : Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
