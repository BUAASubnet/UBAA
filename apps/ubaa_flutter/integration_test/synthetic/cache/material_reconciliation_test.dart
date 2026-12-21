import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

import '../../support/rust_library.dart';

const _indexKey = 'ubaa.material.v2.account-state.v1';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('退出写入失败仍撤销旧内存句柄，不生成协调文件', (tester) async {
    await initializeRustLibrary();
    final root = await Directory.systemTemp.createTemp('ubaa-material-');
    addTearDown(() => root.delete(recursive: true));
    final directory = Directory('${root.path}/materials');
    final transport = _InterruptBeforeRevocation();
    LocalAccountStateStore openAccounts() => LocalAccountStateStore(
      SecureMaterialStore(
        configDirectory: directory.path,
        transport: transport,
      ),
    );
    final old = openAccounts();
    await old.materials.probe();
    final state = await old.retain('fixture-user', retainSession: true);
    final account = state.account!;
    await old.cacheKey(account);
    final binding = await old.bindSnapshot((await old.capture())!);
    final client = await BridgeClient.open(configDir: root.path);
    addTearDown(client.dispose);
    await old.materials.coordinate(() async {
      await binding.validate();
      client.bindAccountGeneration(
        generation: binding.generation,
        retainSession: binding.snapshot.state.canRestore,
        expectedDiagnosticsUsername: binding.account.username,
      );
      old.materials.revokeAuthorization = () async {
        client.revokeAccountGeneration();
      };
    });
    final opened = await BridgeAgendaStore.open(
      configDir: root.path,
      accountId: account.id,
    );
    final live = opened.bindClient(client: client);
    opened.dispose();
    addTearDown(live.dispose);
    expect(await live.unsyncedCount(), 0);

    transport.interrupt = true;
    await expectLater(old.signOut(), throwsA(isA<SecureMaterialException>()));
    expect(await directory.exists(), isFalse);
    await expectLater(
      live.unsyncedCount(),
      throwsA(
        isA<BridgeAgendaError>().having(
          (error) => error.failure,
          'failure',
          BridgeAgendaFailure.superseded,
        ),
      ),
    );
  });
}

final class _InterruptBeforeRevocation extends MemoryMaterials {
  bool interrupt = false;

  @override
  Future<void> write(String key, String value) async {
    if (interrupt && key == _indexKey) throw StateError('合成写入中断');
    await super.write(key, value);
  }
}
