import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final class _Unavailable extends MemorySecureStorageTransport {
  @override
  Future<Map<String, String>> readAll() async => throw StateError('synthetic');
}

final class _ReadOnly extends MemorySecureStorageTransport {
  @override
  Future<void> write(String key, String value) async =>
      throw StateError('无法写入');
}

void main() {
  test('首次保存失败不自动重试，下一次手动登录改用内存客户端', () async {
    final bridge = FakeBridgeAdapter();
    final accounts = MemoryLocalAccountStore(transport: _ReadOnly());
    final session = AppSession(
      configDir: 'fixture',
      bridge: bridge,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    await session.bootstrap();
    const input = LoginInput(username: 'user', password: 'synthetic');
    await expectLater(
      session.login(input),
      throwsA(isA<SecureMaterialException>()),
    );
    expect(bridge.openedPreAuthClients, hasLength(1));
    expect(accounts.ephemeral, isTrue);
    await session.login(input, triggerStartupRevalidation: false);
    expect(bridge.openedPreAuthClients.last.ephemeral, isTrue);
    expect(session.phase.value, AppPhase.home);
  });

  test('安全存储离线时使用临时客户端，无持久密钥、账号、日程或同步', () async {
    final prefs = MemoryPreferenceValues();
    final caps = await createDefaultSessionPlatformCapabilities(
      transport: _Unavailable(),
      preferences: prefs,
    );
    final accounts = caps.accountStore;
    expect(accounts.ephemeral, isTrue);
    expect(await prefs.read(StorageCutover.epochKey), isNull);
    final bridge = FakeBridgeAdapter();
    final session = AppSession(
      configDir: '/fixture',
      localAccountStore: accounts,
      bridge: bridge,
      cleanupNotifications: (_) => fail('临时模式不可调度后台任务'),
    );
    addTearDown(session.dispose);
    await session.bootstrap();
    await session.login(
      const LoginInput(username: 'demo', password: 'pw'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect(bridge.openedPreAuthClients.single.ephemeral, isTrue);
    expect(bridge.accountClients, isEmpty);
    expect(accounts.activeAccountId, matches(r'^[a-f0-9]{32}$'));
    expect(accounts.savedAccounts, isEmpty);
    expect(
      (await accounts.storage.readAll()).keys.where(
        (key) => key.contains('account_key'),
      ),
      isEmpty,
    );
    expect(session.current.agenda, isNull);
    expect(session.current.cloudSync, isNull);
    await session.logout();
    expect(accounts.activeAccountId, isNull);
  });
}
