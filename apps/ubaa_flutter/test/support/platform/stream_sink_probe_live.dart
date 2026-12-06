import 'dart:async';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

void main() {
  const library = String.fromEnvironment('UBAA_PROBE_TEST_LIBRARY');

  setUpAll(() async {
    if (library.isEmpty || !File(library).existsSync()) {
      fail('请先构建 libubaa_flutter_bridge 动态库并传入 UBAA_PROBE_TEST_LIBRARY');
    }
    await RustLib.init(externalLibrary: ExternalLibrary.open(library));
  });

  tearDown(() async {
    disposeProbeEvents();
    await _waitUntil(() => probeActiveTaskCount() == 0);
  });

  test('真实 FRB 2.13.0 StreamSink 支持异步推送、取消退出的任务回收与重订阅隔离', () async {
    expect(bridgeHello(), 'UBAA FRB 2.13.0 ready');
    expect(probeActiveTaskCount(), 0);

    final events1 = <String>[];
    final firstInit = Completer<void>();
    final firstTriggered = Completer<void>();
    final sub1 = subscribeProbeEvents().listen((event) {
      events1.add(event);
      if (event.startsWith('probe:init:') && !firstInit.isCompleted) {
        firstInit.complete();
      }
      if (event.endsWith(':hello-frb') && !firstTriggered.isCompleted) {
        firstTriggered.complete();
      }
    });

    await firstInit.future.timeout(const Duration(seconds: 2));
    expect(probeActiveTaskCount(), 1);
    expect(triggerProbeEvent(message: 'hello-frb'), isTrue);
    await firstTriggered.future.timeout(const Duration(seconds: 2));
    expect(events1, contains('probe:init:1'));
    expect(events1, contains('probe:event:1:hello-frb'));

    // 取消 Dart 订阅后，Rust 后台 Tokio 任务应检测到 ReceivePort 关闭并自动退出。
    await sub1.cancel();
    await _waitUntil(() => probeActiveTaskCount() == 0);

    // 重新订阅并再次覆盖订阅（模拟热重载/重订阅）：只应保留 1 个活跃任务且无 panic/死锁。
    final events2 = <String>[];
    final sub2 = subscribeProbeEvents().listen(events2.add);
    await _waitUntil(() => events2.any((e) => e.startsWith('probe:init:')));
    expect(probeActiveTaskCount(), 1);

    final events3 = <String>[];
    final thirdInit = Completer<void>();
    final sub3 = subscribeProbeEvents().listen((event) {
      events3.add(event);
      if (event.startsWith('probe:init:') && !thirdInit.isCompleted) {
        thirdInit.complete();
      }
    });
    await thirdInit.future.timeout(const Duration(seconds: 2));
    await _waitUntil(() => probeActiveTaskCount() == 1);
    expect(events3.first, 'probe:init:3');

    // 显式 dispose 应立即结束后台任务。
    expect(disposeProbeEvents(), 3);
    await _waitUntil(() => probeActiveTaskCount() == 0);
    await sub2.cancel();
    await sub3.cancel();
  });
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('等待探针条件超时', timeout);
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
