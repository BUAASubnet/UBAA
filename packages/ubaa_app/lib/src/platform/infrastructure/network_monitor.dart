import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 发布系统网络变化和联网状态提示，不代表校园服务可达或已认证。
final class LocalNetworkMonitor {
  LocalNetworkMonitor({
    Future<Set<String>> Function()? readState,
    Stream<Set<String>>? events,
    Duration debounceDuration = defaultDebounceDuration,
  }) : _readState =
           readState ??
           (_android
               ? () async =>
                     _identity(await _methods.invokeMethod<String>('current'))
               : () async => _types(await Connectivity().checkConnectivity())),
       _events =
           events ??
           (_android
               ? const EventChannel('cn.edu.ubaa/default_network/events')
                     .receiveBroadcastStream()
                     .map((value) => _identity(value as String?))
               : ConnectivityPlatform.instance.onConnectivityChanged.map(
                   _types,
                 )),
       _debounceDuration = debounceDuration {
    if (_debounceDuration.isNegative) {
      throw ArgumentError.value(
        debounceDuration,
        'debounceDuration',
        'must not be negative',
      );
    }
    _controller = StreamController<bool>.broadcast(
      onListen: _start,
      onCancel: _stop,
    );
  }

  static const Duration defaultDebounceDuration = Duration(milliseconds: 800);
  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static const _methods = MethodChannel('cn.edu.ubaa/default_network');

  static Set<String> _identity(String? value) =>
      value == null || value.isEmpty ? const <String>{} : <String>{value};

  static Set<String> _types(List<ConnectivityResult> values) => {
    for (final value in values)
      if (value != ConnectivityResult.none) value.name,
  };

  static Set<String> _normalize(Set<String> values) => {
    for (final value in values)
      if (value.isNotEmpty) value,
  };

  final Future<Set<String>> Function() _readState;
  final Stream<Set<String>> _events;
  final Duration _debounceDuration;
  late final StreamController<bool> _controller;
  StreamSubscription<Set<String>>? _subscription;
  Timer? _debounceTimer;
  Set<String>? _committed;
  Set<String>? _pending;
  int _epoch = 0;
  int _revision = 0;
  int _resumeInFlight = 0;
  bool _disposed = false;

  Stream<bool> get changes => _controller.stream;

  /// 后台挂起或取消在途恢复读取，避免迟到结果污染已提交基线。
  void pause() => _stop();

  /// 前台恢复时同步读取当前网络状态并立即提交基线，避免重订阅后 800ms 延迟重复通知。
  Future<({bool online, bool changed})> resume() async {
    if (_disposed) {
      return (online: _committed?.isNotEmpty ?? true, changed: false);
    }
    _cancelDebounce();
    final epoch = _epoch;
    final revision = ++_revision;
    _resumeInFlight++;
    try {
      final state = _normalize(await _readState());
      if (_disposed || epoch != _epoch || revision != _revision) {
        return (online: _committed?.isNotEmpty ?? true, changed: false);
      }
      _cancelDebounce();
      final previous = _committed;
      final changed = previous != null && !setEquals(previous, state);
      _committed = Set<String>.unmodifiable(state);
      _revision++;
      return (online: state.isNotEmpty, changed: changed);
    } on Object {
      return (online: _committed?.isNotEmpty ?? true, changed: false);
    } finally {
      _resumeInFlight--;
    }
  }

  void _start() {
    if (_disposed || _controller.isClosed) return;
    final epoch = ++_epoch;
    final revision = _revision;
    _subscription = _events.listen((state) {
      _revision++;
      _accept(state, epoch);
    }, onError: (Object _) {});
    if (_resumeInFlight == 0) {
      unawaited(_read(epoch, revision));
    }
  }

  Future<void> _read(int epoch, int revision) async {
    try {
      final state = await _readState();
      if (_disposed ||
          epoch != _epoch ||
          revision != _revision ||
          _resumeInFlight > 0) {
        return;
      }
      _accept(state, epoch);
    } on Object {
      /* 临时失败交给既有退避及手动重试。 */
    }
  }

  void _accept(Set<String> rawState, int epoch) {
    if (_disposed || epoch != _epoch || !_controller.hasListener) return;
    final state = _normalize(rawState);

    if (state.isEmpty) {
      _cancelDebounce();
      final committed = _committed;
      if (committed == null || committed.isNotEmpty) {
        _committed = const <String>{};
        _controller.add(false);
      }
      return;
    }

    final committed = _committed;
    if (committed == null) {
      _cancelDebounce();
      _committed = Set<String>.unmodifiable(state);
      return;
    }

    if (setEquals(committed, state)) {
      _cancelDebounce();
      return;
    }

    final pending = _pending;
    if (_debounceTimer != null &&
        pending != null &&
        setEquals(pending, state)) {
      return;
    }

    _scheduleDebounce(state, epoch);
  }

  void _scheduleDebounce(Set<String> state, int epoch) {
    _cancelDebounce();
    final target = Set<String>.unmodifiable(state);
    _pending = target;
    _debounceTimer = Timer(_debounceDuration, () {
      if (_disposed || epoch != _epoch || !_controller.hasListener) return;
      _debounceTimer = null;
      _pending = null;
      final committed = _committed;
      if (committed != null && setEquals(committed, target)) return;
      _committed = target;
      _controller.add(true);
    });
  }

  void _cancelDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _pending = null;
  }

  void _stop() {
    _epoch++;
    _cancelDebounce();
    final subscription = _subscription;
    _subscription = null;
    if (subscription != null) unawaited(subscription.cancel());
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _stop();
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
