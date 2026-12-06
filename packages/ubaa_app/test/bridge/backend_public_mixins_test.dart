import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';

import '../support/bridge/fixtures.dart'
    show currentBridgeContractVersion, FixtureBridgeAccountScope;

void main() {
  test('包入口的两个 Bridge mixin 保留公开生命周期接口', () async {
    final client = _Client();
    final backend = BridgeBackend(client);
    final BridgeBackendRead read = backend;
    final BridgeBackendAppService appService = backend;

    expect(appService.client, same(client));
    expect(appService.agenda, same(backend.agenda));
    expect(appService.bindSharedAccount, backend.bindSharedAccount);
    expect(appService.logoutSharedAccount, backend.logoutSharedAccount);
    expect(await read.exportRawDiagnostics(), '{"enabled":true,"records":[]}');
    read.endLocalSession();
    expect(client.ended, isTrue);
    await read.deactivateOfflineAccount();
    await expectLater(
      read.clearOfflineAccount(accountId: '合成账号'),
      throwsA(isA<BackendException>()),
    );
    await read.dispose();
    expect(client.disposed, isTrue);
  });
}

class _Client with FixtureBridgeAccountScope {
  bool ended = false;
  bool disposed = false;

  @override
  int contractVersion() => currentBridgeContractVersion;

  @override
  Future<String> exportRawDiagnostics() async =>
      '{"enabled":true,"records":[]}';

  @override
  void endLocalSession() => ended = true;

  @override
  Future<void> dispose() async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
