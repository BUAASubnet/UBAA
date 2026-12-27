import 'package:meta/meta.dart';

/// 课堂页面通过宿主提供的能力打开视频。
abstract interface class ClassroomPlaybackCapability<Playback> {
  bool get isAvailable;
  String? get unavailableReason;
  bool get supportsHls;
  List<double> get supportedRates;

  Future<Playback> open(Uri url, {Duration? startAt});
}

/// 画面和状态监听器的具体类型由界面与适配器约定。
abstract interface class ClassroomPlayback<Surface, ObservableState> {
  ObservableState get state;

  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setRate(double rate);
  Future<void> setVolume(double volume);
  Surface buildView();

  /// 画面仍挂载时停止媒体数据流。随后仍须调用 [dispose] 清理界面状态。
  Future<void> stopStreaming();
  Future<void> dispose();
}

@immutable
final class VideoPlaybackState {
  const VideoPlaybackState({
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.buffered = Duration.zero,
    this.isPlaying = false,
    this.isBuffering = false,
    this.rate = 1,
    this.volume = 1,
    this.aspectRatio,
    this.error,
    this.isCompleted = false,
  });

  final Duration position;
  final Duration duration;
  final Duration buffered;
  final bool isPlaying;
  final bool isBuffering;
  final double rate;
  final double volume;
  final double? aspectRatio;
  final String? error;
  final bool isCompleted;
}

final class VideoPlaybackException implements Exception {
  const VideoPlaybackException(this.message);

  final String message;

  @override
  String toString() => message;
}
