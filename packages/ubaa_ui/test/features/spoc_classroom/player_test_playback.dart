part of 'player_page_test.dart';

final class _RecordingPlayback implements VideoPlaybackCapability {
  _RecordingPlayback({
    this.supportsHls = true,
    this.beforeOpen,
    this.beforePlay,
    this.beforePause,
    this.beforeDispose,
  });

  final memory = MemoryVideoPlaybackCapability();
  final opens = <(Uri, Duration?)>[];
  final playbacks = <_RecordedPlayback>[];
  final Future<void> Function(Uri)? beforeOpen;
  final Future<void> Function()? beforePlay, beforePause, beforeDispose;

  @override
  final bool supportsHls;

  @override
  bool get isAvailable => memory.isAvailable;

  @override
  String? get unavailableReason => memory.unavailableReason;

  @override
  List<double> get supportedRates => memory.supportedRates;

  @override
  Future<VideoPlayback> open(Uri url, {Duration? startAt}) async {
    opens.add((url, startAt));
    await beforeOpen?.call(url);
    final playback = _RecordedPlayback(
      await memory.open(url, startAt: startAt),
      url,
      beforePlay,
      beforePause,
      beforeDispose,
    );
    playbacks.add(playback);
    return playback;
  }
}

final class _RecordedPlayback implements VideoPlayback {
  _RecordedPlayback(
    this.memory,
    this.url,
    this.beforePlay,
    this.beforePause,
    this.beforeDispose,
  );

  final MemoryVideoPlayback memory;
  final Uri url;
  final Future<void> Function()? beforePlay, beforePause, beforeDispose;
  final calls = <String>[];

  String? failCommand;
  int streamStops = 0;

  void _checkCommand(String command) {
    if (failCommand == command) {
      throw const VideoPlaybackException('视频播放操作失败');
    }
  }

  @override
  ValueListenable<VideoPlaybackState> get state => memory.state;

  @override
  Future<void> play() async {
    calls.add('播放');
    _checkCommand('播放');
    await beforePlay?.call();
    await memory.play();
  }

  @override
  Future<void> pause() async {
    calls.add('暂停');
    _checkCommand('暂停');
    await beforePause?.call();
    await memory.pause();
  }

  @override
  Future<void> stopStreaming() {
    streamStops++;
    return memory.stopStreaming();
  }

  @override
  Future<void> seekTo(Duration position) async {
    calls.add('跳转');
    _checkCommand('跳转');
    return memory.seekTo(position);
  }

  @override
  Future<void> setRate(double rate) async {
    _checkCommand('倍速');
    await memory.setRate(rate);
  }

  @override
  Future<void> setVolume(double volume) => memory.setVolume(volume);

  @override
  Widget buildView() => SizedBox(key: ValueKey(url));

  @override
  Future<void> dispose() async {
    calls.add('释放');
    try {
      await beforeDispose?.call();
    } finally {
      await memory.dispose();
    }
  }
}

final _teacherUrl = Uri.https('example.invalid', '/teacher.mp4');
final _slidesUrl = Uri.https('example.invalid', '/slides.mp4');
final _liveUrl = Uri.https('example.invalid', '/teacher.m3u8');
