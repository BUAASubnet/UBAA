import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_bindings/ubaa_bindings.dart';

void main() {
  final simpleSource = File('lib/src/rust/api/simple.dart').readAsStringSync();
  final clientSource = File('lib/src/rust/api/client.dart').readAsStringSync();
  final api = _StubSimpleApi();

  setUpAll(() => RustLib.initMock(api: api));

  test('simple.dart 保留 bridgeHello 且不再暴露已退役的 M0 探针入口', () {
    expect(simpleSource, contains('String bridgeHello()'));
    expect(simpleSource, isNot(contains('subscribeProbeEvents')));
    expect(simpleSource, isNot(contains('triggerProbeEvent')));
    expect(simpleSource, isNot(contains('disposeProbeEvents')));
    expect(simpleSource, isNot(contains('probeActiveTaskCount')));
    expect(bridgeHello(), 'UBAA FRB 2.13.0 ready');
  });

  test('BridgeClient 暴露统一单向事件流与 L0b 凭据交互接口', () {
    expect(clientSource, contains('Stream<BridgeEvent> subscribeEvents()'));
    expect(clientSource, contains('void supplyL0BCredential('));
    expect(clientSource, contains('required String requestId'));
    expect(clientSource, contains('required String password'));
    expect(clientSource, contains('void declineL0BCredential('));
  });
}

final class _StubSimpleApi implements RustLibApi {
  @override
  String crateApiSimpleBridgeHello() => 'UBAA FRB 2.13.0 ready';

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
