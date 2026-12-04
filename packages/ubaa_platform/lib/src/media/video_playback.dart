import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:ubaa_domain/ubaa_domain.dart'
    show
        ClassroomPlayback,
        ClassroomPlaybackCapability,
        VideoPlaybackException,
        VideoPlaybackState;

import '../app_information.dart';

export 'package:ubaa_domain/ubaa_domain.dart'
    show VideoPlaybackException, VideoPlaybackState;

abstract interface class VideoPlaybackCapability
    implements ClassroomPlaybackCapability<VideoPlayback> {}

abstract interface class VideoPlayback
    implements ClassroomPlayback<Widget, ValueListenable<VideoPlaybackState>> {}

void validateVideoPlaybackUrl(Uri url) {
  if (!url.isScheme('https') || url.host.isEmpty || url.userInfo.isNotEmpty) {
    throw const VideoPlaybackException('只支持不含登录信息的 HTTPS 视频地址');
  }
}

Future<void> openExternally(
  Uri url, {
  Future<bool> Function(Uri)? opener,
}) async {
  validateVideoPlaybackUrl(url);
  try {
    if (await (opener ?? openExternalUrl)(url)) return;
  } on Object {
    throw const VideoPlaybackException('无法使用外部播放器打开视频');
  }
  throw const VideoPlaybackException('无法使用外部播放器打开视频');
}

final class UnavailableVideoPlayback implements VideoPlaybackCapability {
  const UnavailableVideoPlayback({this.unavailableReason = '当前平台不支持应用内播放'});

  @override
  final String unavailableReason;
  @override
  bool get isAvailable => false;
  @override
  bool get supportsHls => false;
  @override
  List<double> get supportedRates => const [];

  @override
  Future<VideoPlayback> open(Uri url, {Duration? startAt}) async {
    validateVideoPlaybackUrl(url);
    throw VideoPlaybackException(unavailableReason);
  }
}

final class MemoryVideoPlaybackCapability implements VideoPlaybackCapability {
  MemoryVideoPlaybackCapability({this.duration = const Duration(minutes: 30)});

  final Duration duration;
  MemoryVideoPlayback? lastPlayback;

  @override
  bool get isAvailable => true;
  @override
  String? get unavailableReason => null;
  @override
  bool get supportsHls => true;
  @override
  List<double> get supportedRates => const [0.75, 1, 1.25, 1.5, 2, 3];

  @override
  Future<MemoryVideoPlayback> open(Uri url, {Duration? startAt}) async {
    validateVideoPlaybackUrl(url);
    return lastPlayback = MemoryVideoPlayback._(
      VideoPlaybackState(
        position: startAt ?? Duration.zero,
        duration: duration,
        buffered: duration,
        aspectRatio: 16 / 9,
      ),
      supportedRates,
    );
  }
}

final class MemoryVideoPlayback implements VideoPlayback {
  MemoryVideoPlayback._(VideoPlaybackState initial, this._rates)
    : _state = ValueNotifier(initial);

  final ValueNotifier<VideoPlaybackState> _state;
  final List<double> _rates;
  bool _disposed = false;

  @override
  ValueListenable<VideoPlaybackState> get state => _state;

  void replaceState(VideoPlaybackState value) {
    if (!_disposed) _state.value = value;
  }

  void _update({
    Duration? position,
    bool? playing,
    double? rate,
    double? volume,
  }) {
    if (_disposed) return;
    final value = _state.value;
    replaceState(
      VideoPlaybackState(
        position: position ?? value.position,
        duration: value.duration,
        buffered: value.buffered,
        isPlaying: playing ?? value.isPlaying,
        isBuffering: value.isBuffering,
        rate: rate ?? value.rate,
        volume: volume ?? value.volume,
        aspectRatio: value.aspectRatio,
        error: value.error,
        isCompleted: value.isCompleted && position == null && playing != true,
      ),
    );
  }

  @override
  Future<void> play() async => _update(playing: true);
  @override
  Future<void> pause() async => _update(playing: false);

  @override
  Future<void> stopStreaming() => pause();

  @override
  Future<void> seekTo(Duration position) async => _update(position: position);

  @override
  Future<void> setRate(double rate) async {
    if (_disposed) return;
    if (!_rates.contains(rate)) throw const VideoPlaybackException('不支持此播放倍速');
    _update(rate: rate);
  }

  @override
  Future<void> setVolume(double volume) async =>
      _update(volume: volume.clamp(0.0, 1.0).toDouble());

  @override
  Widget buildView() => const SizedBox.shrink();

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await Future<void>.value();
    _state.dispose();
  }
}
