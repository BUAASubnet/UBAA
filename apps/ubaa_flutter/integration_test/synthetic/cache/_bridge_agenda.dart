import 'dart:io';

import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_test_support/recovery.dart' show MemoryMaterials;

final _materials = <String, SecureMaterialStore>{};

/// 使用合成材料打开本地账号域。
Future<LocalAccountStateStore> openAccounts(Directory root) async {
  await root.create(recursive: true);
  final key = await root.resolveSymbolicLinks();
  final materials = _materials.putIfAbsent(
    key,
    () => SecureMaterialStore(
      transport: MemoryMaterials(),
      configDirectory: root.path,
    ),
  );
  await materials.probe();
  return LocalAccountStateStore(materials);
}

Future<BridgeClient> openFencedClient(
  Directory root,
  LocalAccountStateStore accounts,
) async {
  final binding = await accounts.bindSnapshot((await accounts.capture())!);
  final client = await BridgeClient.open(configDir: root.path);
  await accounts.materials.coordinate(() async {
    await binding.validate();
    client.bindAccountGeneration(
      generation: binding.generation,
      retainSession: binding.snapshot.state.canRestore,
      expectedDiagnosticsUsername: binding.account.username,
    );
    accounts.materials.revokeAuthorization = () async {
      client.revokeAccountGeneration();
    };
  });
  return client;
}
