import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_ohos/main.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  testWidgets('OHOS 薄宿主使用共享登录界面', (tester) async {
    await tester.pumpWidget(
      UbaaOhosApp(
        backend: _OhosTestBridgeAdapter(),
        credentialVault: MemoryCredentialVault(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('UBAA 登录'), findsOneWidget);
  });
}

final class _OhosTestBridgeAdapter implements BridgeAdapter {
  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    Object? appService,
  }) async => _OhosTestClient();

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    Object? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => throw UnimplementedError();
}

final class _OhosTestClient implements BridgeSessionClient {
  @override
  int get contractVersion => supportedBridgeContractVersion;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => const Stream.empty();

  @override
  Future<void> dispose() async {}

  @override
  Future<bool> hasSavedSession() async => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
