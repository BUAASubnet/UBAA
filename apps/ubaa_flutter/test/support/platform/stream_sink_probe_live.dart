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

  test('已取消的模型请求通过订阅交付终态，不产生未处理异步异常', () async {
    final turn = await BridgeAiTurn.open(
      baseUrl: 'https://example.invalid',
      model: 'demo',
      apiKey: 'fixture',
    );
    addTearDown(turn.dispose);
    turn.cancel();
    final chunk = await turn.chat(prompt: '取消').single;
    expect(chunk.failure, BridgeAiFailure.cancelled);
    expect(chunk.text, isEmpty);
  });

  test('真实 FRB 2.13.0 BridgeClient.subscribeEvents 支持订阅、取消与重订阅清理', () async {
    expect(bridgeHello(), 'UBAA FRB 2.13.0 ready');
    final tempDir = await Directory.systemTemp.createTemp(
      'ubaa_frb_sink_probe_',
    );
    BridgeClient? client;
    try {
      client = await BridgeClient.open(configDir: tempDir.path);
      final events1 = <BridgeEvent>[];
      final sub1 = client.subscribeEvents().listen(events1.add);
      client.onNetworkChanged(online: false);

      final events2 = <BridgeEvent>[];
      final sub2 = client.subscribeEvents().listen(events2.add);

      await client.dispose();
      await sub1.cancel();
      await sub2.cancel();
      client = null;
    } finally {
      await client?.dispose();
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    }
  });
}
