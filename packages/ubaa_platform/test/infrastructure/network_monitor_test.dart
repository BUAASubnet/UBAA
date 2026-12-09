import 'dart:async';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.macOS);
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('跨平台 ConnectivityResult 集合去重与多接口切换', () {
    for (final platform in const [
      TargetPlatform.macOS,
      TargetPlatform.iOS,
      TargetPlatform.linux,
      TargetPlatform.windows,
    ]) {
      debugDefaultTargetPlatformOverride = platform;
      fakeAsync((time) {
        final previous = ConnectivityPlatform.instance;
        final fake = _FakeConnectivityPlatform(
          initial: const [ConnectivityResult.wifi, ConnectivityResult.wifi],
        );
        ConnectivityPlatform.instance = fake;
        final monitor = LocalNetworkMonitor();
        addTearDown(() {
          monitor.dispose();
          ConnectivityPlatform.instance = previous;
        });

        final hints = <bool>[];
        final sub = monitor.changes.listen(hints.add);
        time.flushMicrotasks();
        expect(hints, isEmpty);

        // 相同接口重复或含 none 的事件不会重复触发。
        fake.emit(const [ConnectivityResult.wifi]);
        fake.emit(const [ConnectivityResult.wifi, ConnectivityResult.none]);
        time.elapse(const Duration(seconds: 2));
        expect(hints, isEmpty);

        // 新增第二个接口：800ms 防抖后触发一次，顺序不同视为同一集合。
        fake.emit(const [ConnectivityResult.wifi, ConnectivityResult.ethernet]);
        time.elapse(const Duration(milliseconds: 799));
        expect(hints, isEmpty);
        time.elapse(const Duration(milliseconds: 1));
        expect(hints, [true]);

        fake.emit(const [ConnectivityResult.ethernet, ConnectivityResult.wifi]);
        time.elapse(const Duration(seconds: 2));
        expect(hints, [true]);

        // 仅剩 none 时 0ms 立即收敛为离线。
        fake.emit(const [ConnectivityResult.none]);
        time.flushMicrotasks();
        expect(hints, [true, false]);

        unawaited(sub.cancel());
        monitor.dispose();
        fake.dispose();
        ConnectivityPlatform.instance = previous;
      });
    }
  });

  test('Android 原生通道事件去重、800ms 防抖与 0ms 断网收敛', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const methods = MethodChannel('cn.edu.ubaa/default_network');
    const eventChannelName = 'cn.edu.ubaa/default_network/events';
    final codec = const StandardMethodCodec();
    var currentHandle = '336';

    messenger.setMockMethodCallHandler(methods, (call) async {
      if (call.method == 'current') return currentHandle;
      return null;
    });
    messenger.setMockMessageHandler(eventChannelName, (message) async {
      final call = codec.decodeMethodCall(message);
      if (call.method == 'listen' || call.method == 'cancel') {
        return codec.encodeSuccessEnvelope(null);
      }
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(methods, null);
      messenger.setMockMessageHandler(eventChannelName, null);
    });

    fakeAsync((time) {
      final monitor = LocalNetworkMonitor();
      final hints = <bool>[];
      final sub = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      expect(hints, isEmpty);

      void pushHandle(String? value) {
        messenger.handlePlatformMessage(
          eventChannelName,
          codec.encodeSuccessEnvelope(value),
          (_) {},
        );
      }

      pushHandle('336');
      pushHandle('336');
      time.elapse(const Duration(seconds: 1));
      expect(hints, isEmpty);

      pushHandle('337');
      time.elapse(const Duration(milliseconds: 799));
      expect(hints, isEmpty);
      time.elapse(const Duration(milliseconds: 1));
      expect(hints, [true]);

      pushHandle(null);
      time.flushMicrotasks();
      expect(hints, [true, false]);

      pushHandle('');
      time.flushMicrotasks();
      expect(hints, [true, false]);

      pushHandle('338');
      time.elapse(const Duration(milliseconds: 800));
      expect(hints, [true, false, true]);

      unawaited(sub.cancel());
      monitor.dispose();
      time.flushMicrotasks();
    });
  });

  test('0ms 断网收敛：空集合立即取消待触发的 800ms 联网定时器', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final monitor = LocalNetworkMonitor(
        readState: () async => {'wifi'},
        events: events.stream,
      );
      final hints = <bool>[];
      final sub = monitor.changes.listen(hints.add);
      time.flushMicrotasks();

      // 在线切换中突然断网：立即取消 800ms 定时器并 0ms 发出 false。
      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 200));
      expect(hints, isEmpty);
      expect(time.pendingTimers, isNotEmpty);

      events.add(const <String>{});
      time.flushMicrotasks();
      expect(hints, [false]);

      time.elapse(const Duration(seconds: 2));
      expect(hints, [false]);

      // 离线短暂闪烁恢复后又掉线：取消 800ms 定时器，不误报 true 或重复 false。
      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 300));
      events.add(const <String>{});
      time.flushMicrotasks();
      time.elapse(const Duration(seconds: 2));
      expect(hints, [false]);

      unawaited(sub.cancel());
      monitor.dispose();
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('800ms 防抖迟滞：快速抖动合并为单次通知且不因重复事件饿死', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final monitor = LocalNetworkMonitor(
        readState: () async => const <String>{},
        events: events.stream,
      );
      final hints = <bool>[];
      final sub = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      expect(hints, [false]);

      // 离线 -> 在线快速抖动：每次变化重置 800ms 窗口，最终仅合并发 1 次 true。
      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 300));
      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 300));
      events.add({'wifi', 'mobile'});
      time.elapse(const Duration(milliseconds: 300));
      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 799));
      expect(hints, [false]);

      // 同一待生效状态的重复通知不能重置计时器导致饿死。
      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 1));
      expect(hints, [false, true]);
      expect(time.periodicTimerCount, 0);

      // 已在线时短暂切换后又回退到原接口，直接收敛且不触发通知。
      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 300));
      events.add({'mobile'});
      time.elapse(const Duration(seconds: 2));
      expect(hints, [false, true]);

      unawaited(sub.cancel());
      monitor.dispose();
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('支持注入防抖时长并校验负数参数', () {
    expect(
      () => LocalNetworkMonitor(
        debounceDuration: const Duration(milliseconds: -1),
      ),
      throwsArgumentError,
    );

    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final monitor = LocalNetworkMonitor(
        readState: () async => const <String>{},
        events: events.stream,
        debounceDuration: const Duration(milliseconds: 250),
      );
      final hints = <bool>[];
      final sub = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      expect(hints, [false]);

      events.add({'wifi'});
      time.elapse(const Duration(milliseconds: 249));
      expect(hints, [false]);
      time.elapse(const Duration(milliseconds: 1));
      expect(hints, [false, true]);

      unawaited(sub.cancel());
      monitor.dispose();
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('迟到查询不覆盖新事件，取消订阅与重订阅状态一致', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final gate = Completer<Set<String>>();
      var calls = 0;
      final hints = <bool>[];
      final monitor = LocalNetworkMonitor(
        readState: () => ++calls == 1 ? gate.future : Future.value({'mobile'}),
        events: events.stream,
      );

      final first = monitor.changes.listen(hints.add);
      events.add({'wifi'});
      time.flushMicrotasks();
      expect(hints, isEmpty);

      unawaited(first.cancel());
      time.flushMicrotasks();
      expect(events.hasListener, isFalse);

      final second = monitor.changes.listen(hints.add);
      time.flushMicrotasks();
      gate.complete({'ethernet'});
      time.flushMicrotasks();
      // 迟到查询被忽略，仅在 800ms 后由第二次订阅的 {'mobile'} 触发切换。
      time.elapse(const Duration(milliseconds: 800));
      expect(hints, [true]);

      events.add({'mobile'});
      time.elapse(const Duration(seconds: 1));
      expect(hints, [true]);

      unawaited(second.cancel());
      monitor.dispose();
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });

  test('dispose 清理活跃定时器、底层订阅及迟到读取且幂等', () {
    fakeAsync((time) {
      final events = StreamController<Set<String>>.broadcast();
      final gate = Completer<Set<String>>();
      var readCount = 0;
      final monitor = LocalNetworkMonitor(
        readState: () {
          readCount++;
          return readCount == 1 ? Future.value({'wifi'}) : gate.future;
        },
        events: events.stream,
      );

      final hints = <bool>[];
      var done = false;
      final sub = monitor.changes.listen(hints.add, onDone: () => done = true);
      time.flushMicrotasks();

      // 挂起 800ms 定时器期间调用 dispose。
      events.add({'mobile'});
      time.elapse(const Duration(milliseconds: 200));
      expect(events.hasListener, isTrue);

      monitor.dispose();
      monitor.dispose();
      time.flushMicrotasks();

      expect(done, isTrue);
      expect(events.hasListener, isFalse);
      time.elapse(const Duration(seconds: 2));
      expect(hints, isEmpty);

      // dispose 后再次监听应直接结束，不启动上游监听或读取。
      var postDisposeDone = false;
      monitor.changes.listen((_) {}, onDone: () => postDisposeDone = true);
      time.flushMicrotasks();
      expect(postDisposeDone, isTrue);
      expect(readCount, 1);
      expect(events.hasListener, isFalse);

      // 初始 readState 尚未返回时调用 dispose，迟到结果被安全忽略。
      final pendingMonitor = LocalNetworkMonitor(
        readState: () => gate.future,
        events: events.stream,
      );
      final pendingHints = <bool>[];
      final pendingSub = pendingMonitor.changes.listen(pendingHints.add);
      time.flushMicrotasks();
      pendingMonitor.dispose();
      gate.complete(const <String>{});
      time.flushMicrotasks();
      expect(pendingHints, isEmpty);

      unawaited(pendingSub.cancel());
      unawaited(sub.cancel());
      unawaited(events.close());
      time.flushMicrotasks();
    });
  });
}

final class _FakeConnectivityPlatform extends ConnectivityPlatform {
  _FakeConnectivityPlatform({required List<ConnectivityResult> initial})
    : _current = initial;

  final List<ConnectivityResult> _current;
  final _controller = StreamController<List<ConnectivityResult>>.broadcast();

  @override
  Future<List<ConnectivityResult>> checkConnectivity() async => _current;

  @override
  Stream<List<ConnectivityResult>> get onConnectivityChanged =>
      _controller.stream;

  void emit(List<ConnectivityResult> results) {
    _controller.add(results);
  }

  void dispose() {
    unawaited(_controller.close());
  }
}
