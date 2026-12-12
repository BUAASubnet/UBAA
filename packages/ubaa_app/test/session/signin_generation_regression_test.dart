import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

enum _Stage { first, unavailable, credential, recovery, retry, retryFailed }

final class _Client extends FakeBridgeSessionClient {
  _Client(this.stage);
  final _Stage stage;
  final waiting = AsyncPause();
  final handle = FakeSigninScanHandle();
  int prepared = 0;
  int restored = 0;

  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    if (++prepared == 1) {
      if (stage == _Stage.first) {
        await waiting.pause();
        return handle;
      }
      if (stage == _Stage.unavailable) await waiting.pause();
      throw BackendException(
        UbaaErrorCode.authenticationRequired,
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/auth/ibuaa/mod.rs:152","stage":"ibuaa_native","reason":"native_session_unavailable"}',
        ),
      );
    }
    if (stage == _Stage.retryFailed) {
      await waiting.pause();
      throw const BackendException(UbaaErrorCode.timeout);
    }
    if (stage == _Stage.retry) await waiting.pause();
    return handle;
  }

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {
    restored++;
    if (stage == _Stage.recovery) await waiting.pause();
  }
}

final class _Vault extends MemoryCredentialVault {
  _Vault(this.client)
    : super(
        initial: const Credential(
          username: 'fixture-user',
          password: 'fixture-before',
          autoLogin: true,
        ),
      );
  final _Client client;
  int reads = 0;

  @override
  Future<Credential?> read() async {
    reads++;
    final saved = await super.read();
    if (client.stage == _Stage.credential) await client.waiting.pause();
    return saved;
  }
}

void main() {
  test('外部同号重登后拒绝旧作用域发起首次扫码准备', () async {
    final accounts = await savedAccounts() as SecureLocalAccountStore;
    final client = _Client(_Stage.first);
    final vault = _Vault(client);
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await SecureLocalAccountStore(
      accounts.materials,
    ).retain('fixture-user', retainSession: true);
    client.waiting.release();
    await expectLater(
      session.prepareSigninScan(),
      throwsA(
        isA<BackendException>().having(
          (e) => e.code,
          '错误码',
          UbaaErrorCode.operationConflict,
        ),
      ),
    );
    expect((vault.reads, client.prepared), (0, 0));
  });

  for (final stage in _Stage.values) {
    for (final change in ['未变化', '外部同号重登', '原地重认证']) {
      test('扫码准备 ${stage.name} 等待期间$change，不跨代取钥、恢复、补跑或交付', () async {
        final accounts = await savedAccounts() as SecureLocalAccountStore;
        final client = _Client(stage);
        final vault = _Vault(client);
        final session = AppSession(
          configDir: '/fixture',
          bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
          credentialVault: vault,
        );
        addTearDown(session.dispose);
        await session.bootstrap(triggerStartupRevalidation: false);
        final before = (await accounts.read())!.generation;
        final scan = session.prepareSigninScan();
        await client.waiting.reached;
        if (change == '原地重认证') {
          await session.reauthenticateInPlace(
            const LoginInput(
              username: 'fixture-user',
              password: 'fixture-after',
              rememberPassword: true,
              autoLogin: true,
            ),
          );
        } else if (change == '外部同号重登') {
          await SecureLocalAccountStore(
            accounts.materials,
          ).retain('fixture-user', retainSession: true);
        }
        final changed = change != '未变化';
        expect((await accounts.read())!.generation, before + (changed ? 1 : 0));
        client.waiting.release();
        if (changed) {
          await expectLater(
            scan,
            throwsA(
              isA<BackendException>().having(
                (e) => e.code,
                '错误码',
                UbaaErrorCode.operationConflict,
              ),
            ),
          );
        } else if (stage == _Stage.retryFailed) {
          await expectLater(
            scan,
            throwsA(
              isA<BackendException>().having(
                (e) => e.code,
                '错误码',
                UbaaErrorCode.timeout,
              ),
            ),
          );
        } else {
          expect(await scan, same(client.handle));
        }
        expect(
          client.handle.cancelled,
          changed && (stage == _Stage.first || stage == _Stage.retry),
        );
        expect(client.handle.committedQrs, isEmpty);
        expect(client.writeOperations, isEmpty);
        final expected = switch (stage) {
          _Stage.first => (0, 0, 1),
          _Stage.unavailable when changed => (0, 0, 1),
          _Stage.credential when changed => (1, 0, 1),
          _Stage.recovery when changed => (1, 1, 1),
          _ => (1, 1, 2),
        };
        expect((vault.reads, client.restored, client.prepared), expected);
      });
    }
  }
}
