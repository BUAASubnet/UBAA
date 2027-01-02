import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/platform.dart' show DiagnosticHistory;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('准备阶段恢复失败保留原始原因与恢复错误，未进入写入', () async {
    final fakeClient = _ParityClient();
    final accounts = MemoryLocalAccountStore(
      password: "synthetic-password",
      initialAccount: const LocalAccount(
        id: '0123456789abcdef0123456789abcdef',
        username: '20250001',
      ),
    );
    final session = AppSession(
      configDir: 'test-config',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => fakeClient),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(
      session.prepareSigninScan(),
      throwsA(isA<BackendException>()),
    );
    final records = session.diagnostics.records;
    expect(records, hasLength(2));
    expect(records.last.relatedIssueId, records.first.issueId);
    expect(records.last.code, UbaaErrorCode.timeout);
    expect(records.first.diagnostic?.reason, 'native_session_unavailable');
    expect(session.diagnostics.recent, hasLength(1));
    expect(fakeClient.prepareSigninCalls, 1);
    expect(fakeClient.reauthIbuaaCalls, 1);
  });
}

final class _ParityClient extends FakeBridgeSessionClient {
  int prepareSigninCalls = 0;
  int reauthIbuaaCalls = 0;

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {
    reauthIbuaaCalls++;
    throw const BackendException(UbaaErrorCode.timeout);
  }

  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    prepareSigninCalls++;

    throw BackendException(
      UbaaErrorCode.authenticationRequired,
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/auth/ibuaa/mod.rs:152","stage":"ibuaa_native","reason":"native_session_unavailable"}',
      ),
    );
  }
}
