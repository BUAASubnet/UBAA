import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_bindings/ubaa_bindings.dart';

void main() {
  final source = File('lib/src/rust/api/simple.dart').readAsStringSync();
  final api = _ProbeMockApi();

  setUpAll(() => RustLib.initMock(api: api));

  tearDown(() async {
    await api.reset();
  });

  test('simple.dart 保留 bridgeHello 并暴露 StreamSink 探针签名', () {
    expect(source, contains('String bridgeHello()'));
    expect(source, contains('Stream<String> subscribeProbeEvents()'));
    expect(
      source,
      contains('bool triggerProbeEvent({required String message})'),
    );
    expect(source, contains('int disposeProbeEvents()'));
    expect(source, contains('int probeActiveTaskCount()'));
    expect(bridgeHello(), 'UBAA FRB 2.13.0 ready');
  });

  test('StreamSink 探针支持事件推送、取消和重新订阅清理', () async {
    final received = <String>[];
    final sub1 = subscribeProbeEvents().listen(received.add);
    await pumpEventQueue();

    expect(probeActiveTaskCount(), 1);
    expect(received, ['probe:init:1']);
    expect(triggerProbeEvent(message: 'ping'), isTrue);
    await pumpEventQueue();
    expect(received, ['probe:init:1', 'probe:event:1:ping']);

    await sub1.cancel();
    expect(probeActiveTaskCount(), 0);
    expect(triggerProbeEvent(message: 'after-cancel'), isFalse);

    final received2 = <String>[];
    final sub2 = subscribeProbeEvents().listen(received2.add);
    await pumpEventQueue();
    expect(probeActiveTaskCount(), 1);
    expect(received2, ['probe:init:2']);
    expect(disposeProbeEvents(), 2);
    expect(probeActiveTaskCount(), 0);
    await sub2.cancel();
  });
}

final class _ProbeMockApi implements RustLibApi {
  int _generation = 0;
  StreamController<String>? _controller;
  bool _active = false;

  Future<void> reset() async {
    _active = false;
    final controller = _controller;
    _controller = null;
    await controller?.close();
  }

  @override
  String crateApiSimpleBridgeHello() => 'UBAA FRB 2.13.0 ready';

  @override
  Stream<String> crateApiSimpleSubscribeProbeEvents() {
    _controller?.close();
    _generation += 1;
    final generation = _generation;
    _active = true;
    late final StreamController<String> controller;
    controller = StreamController<String>(
      onCancel: () {
        if (identical(_controller, controller)) {
          _active = false;
          _controller = null;
        }
      },
    );
    _controller = controller;
    controller.add('probe:init:$generation');
    return controller.stream;
  }

  @override
  bool crateApiSimpleTriggerProbeEvent({required String message}) {
    final controller = _controller;
    if (!_active || controller == null || controller.isClosed) {
      return false;
    }
    controller.add('probe:event:$_generation:$message');
    return true;
  }

  @override
  int crateApiSimpleDisposeProbeEvents() {
    final controller = _controller;
    if (!_active || controller == null) {
      return 0;
    }
    _active = false;
    _controller = null;
    unawaited(controller.close());
    return _generation;
  }

  @override
  int crateApiSimpleProbeActiveTaskCount() => _active ? 1 : 0;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
