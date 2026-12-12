import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('RequestL0bCredential：开启自动登录且账号匹配时一次性供给密码，否则拒绝', () async {
    final client = FakeBridgeSessionClient(accountId: 'l0b-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-l0b', username: 'l0b-user'),
    );
    final vault = MemoryCredentialVault(
      initial: const Credential(
        username: 'l0b-user',
        password: 'vault-secret',
        autoLogin: true,
      ),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-supply',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-1'));
    await Future<void>.delayed(Duration.zero);

    expect(client.suppliedL0bCredentials, [
      (requestId: 'req-1', password: 'vault-secret'),
    ]);
    expect(client.declinedL0bRequestIds, isEmpty);

    // 关闭 autoLogin 或清空凭据后应礼貌拒绝，让 Core 触发 AuthNeedsInteraction
    await vault.save(
      const Credential(
        username: 'l0b-user',
        password: 'vault-secret',
        autoLogin: false,
      ),
    );
    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-2'));
    await Future<void>.delayed(Duration.zero);
    expect(client.declinedL0bRequestIds, ['req-2']);
  });

  test('L0b 拒绝/超时后 AuthNeedsInteraction 弹出横幅提示但保留所有缓存页面可读（不踢出主页）', () async {
    final client = FakeBridgeSessionClient(accountId: 'l0b-user');
    final adapter = FakeBridgeAdapter(
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: <String, BootstrapData>{
        'l0b-user': sampleBootstrapData(
          accountId: 'l0b-user',
          todayDetails: const <FeatureDetail>[FeatureDetail(title: '缓存课表依然可读')],
        ),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-l0b2', username: 'l0b-user'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-decline',
      bridge: adapter,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);

    client.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-deny'));
    await Future<void>.delayed(Duration.zero);
    expect(client.declinedL0bRequestIds, ['req-deny']);

    client.emitEvent(const AuthNeedsInteractionEvent(reason: '需要手工输入验证码'));
    await Future<void>.delayed(Duration.zero);

    expect(session.phase.value, AppPhase.home);
    expect(session.needsInteraction.value, '需要手工输入验证码');
    expect(
      session.store.scheduleToday.value.data?.details.single.title,
      '缓存课表依然可读',
    );

    // 重新认证通过 SessionChanged(authenticated: true) 自动清除横幅
    client.emitEvent(
      const SessionChangedEvent(
        route: ConnectionMode.direct,
        authenticated: true,
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(session.needsInteraction.value, isNull);
  });

  for (final changed in [false, true]) {
    test('共享运行时：只给取钥前的账号代次回填，期间同号重登：$changed', () async {
      final accounts = await savedAccounts() as SecureLocalAccountStore;
      final client = _CredentialClient();
      final pause = AsyncPause();
      final session = AppSession(
        configDir: '/fixture',
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: accounts,
        credentialVault: _PausedVault(
          const Credential(
            username: 'fixture-user',
            password: 'fixture',
            autoLogin: true,
          ),
          pause,
        ),
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      client.emitEvent(const RequestL0bCredentialEvent(requestId: 'old'));
      await pause.reached;
      if (changed) await accounts.retain('fixture-user', retainSession: true);
      pause.release();
      await client.finished.future;
      expect(client.suppliedL0bCredentials.length, changed ? 0 : 1);
      expect(client.declinedL0bRequestIds, changed ? ['old'] : isEmpty);
    });
  }

  test('AsyncPause 并发：保险箱读取滞后且期间账号切换时丢弃旧 L0b 响应不泄漏', () async {
    final vaultPause = AsyncPause();
    final clientA = FakeBridgeSessionClient(accountId: 'user-a');
    final clientB = FakeBridgeSessionClient(accountId: 'user-b');
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => clientB,
      accountClientFactory: (_, id) => id == 'user-a' ? clientA : clientB,
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-a', username: 'user-a'),
    );
    final vault = _PausedVault(
      const Credential(username: 'user-a', password: 'pw-a', autoLogin: true),
      vaultPause,
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-l0b-race',
      bridge: adapter,
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    clientA.emitEvent(const RequestL0bCredentialEvent(requestId: 'req-a'));
    await vaultPause.reached;

    await session.logout();
    vaultPause.release();
    await Future<void>.delayed(Duration.zero);

    expect(clientA.suppliedL0bCredentials, isEmpty);
    expect(clientA.declinedL0bRequestIds, isEmpty);
  });
}

final class _PausedVault extends CredentialVault {
  _PausedVault(this.value, this.pause);

  final Credential value;
  final AsyncPause pause;

  @override
  bool get isAvailable => true;

  @override
  Future<void> clear() async {}

  @override
  Future<Credential?> load() async {
    await pause.pause();
    return value;
  }

  @override
  Future<void> save(Credential credential) async {}
}

final class _CredentialClient extends FakeBridgeSessionClient {
  final finished = Completer<void>();

  @override
  void supplyL0bCredential(String requestId, String password) {
    super.supplyL0bCredential(requestId, password);
    finished.complete();
  }

  @override
  void declineL0bCredential(String requestId) {
    super.declineL0bCredential(requestId);
    finished.complete();
  }
}
