import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('MailCredentialStore 按账号隔离读写、脱敏 toString，并在账号清理时原子擦除', () async {
    final root = await Directory.systemTemp.createTemp('mail-cred-store-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryMaterialTransport();
    final materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();

    final accounts = LocalAccountStateStore(materials);
    final activated = await accounts.activate(
      '20260001',
      retainSession: true,
      directory: root.path,
    );
    final accountId = activated.owner!.id;
    final snapshot = (await accounts.capture())!;
    final store = MailCredentialStore.fromSnapshot(accounts, snapshot);

    expect(await store.read(), isNull);
    const cred = MailCredential(
      email: '20260001@buaa.edu.cn',
      password: 'fixture-app-password',
      aliases: ['alice@buaa.edu.cn'],
    );
    expect(cred.toString(), isNot(contains('fixture-app-password')));
    expect(cred.toString(), isNot(contains('20260001')));
    expect(cred.toString(), isNot(contains('alice@buaa.edu.cn')));
    expect(store.toString(), isNot(contains(accountId)));

    await store.save(cred);
    expect(await store.read(), cred);

    await store.updateAliases(['alice@buaa.edu.cn', 'bob@buaa.edu.cn']);
    expect(
      await store.read(),
      const MailCredential(
        email: '20260001@buaa.edu.cn',
        password: 'fixture-app-password',
        aliases: ['alice@buaa.edu.cn', 'bob@buaa.edu.cn'],
      ),
    );
    expect(
      await materials.read(LocalAccountStateStore.mailCredentialKey(accountId)),
      isNotNull,
    );

    // 账号清理事务必须原子擦除 mail-credential.v1.$accountId
    await accounts.clear(accountId, directory: root.path);
    expect(
      await materials.read(LocalAccountStateStore.mailCredentialKey(accountId)),
      isNull,
    );
    await expectLater(store.read(), throwsA(isA<LocalAccountConflict>()));
  });

  test(
    'LocalAccountStateStore.revokeBinding 落盘前原子删除 mail-credential.v1.<id>',
    () async {
      final root = await Directory.systemTemp.createTemp('mail-revoke-');
      addTearDown(() => root.delete(recursive: true));
      final transport = _MemoryMaterialTransport();
      final materials = SecureMaterialStore(
        transport: transport,
        configDirectory: root.path,
      );
      await materials.probe();

      final accounts = LocalAccountStateStore(materials);
      final activated = await accounts.activate(
        '20260003',
        retainSession: true,
        directory: root.path,
      );
      final accountId = activated.owner!.id;
      final snapshot = (await accounts.capture())!;
      final store = MailCredentialStore.fromSnapshot(accounts, snapshot);
      await store.save(
        const MailCredential(
          email: '20260003@buaa.edu.cn',
          password: 'fixture-revoke-pwd',
        ),
      );
      expect(
        await materials.read(
          LocalAccountStateStore.mailCredentialKey(accountId),
        ),
        isNotNull,
      );

      await accounts.revokeBinding(snapshot);
      expect(
        await materials.read(
          LocalAccountStateStore.mailCredentialKey(accountId),
        ),
        isNull,
      );
    },
  );

  test('安全存储删除失败时 MailCredentialStore.clear 向上抛错不吞错', () async {
    final root = await Directory.systemTemp.createTemp('mail-delete-fail-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryMaterialTransport();
    final materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();

    final accounts = LocalAccountStateStore(materials);
    await accounts.activate(
      '20260004',
      retainSession: true,
      directory: root.path,
    );
    final snapshot = (await accounts.capture())!;
    final store = MailCredentialStore.fromSnapshot(accounts, snapshot);
    await store.save(
      const MailCredential(
        email: '20260004@buaa.edu.cn',
        password: 'fixture-fail-pwd',
      ),
    );

    transport.failDelete = true;
    await expectLater(store.clear(), throwsA(isA<SecureMaterialException>()));
  });

  test('MailCredentialStore 兼容不含 aliases 字段的旧版 JSON 记录', () async {
    final root = await Directory.systemTemp.createTemp('mail-legacy-json-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryMaterialTransport();
    final materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();

    final accounts = LocalAccountStateStore(materials);
    final activated = await accounts.activate(
      '20260005',
      retainSession: true,
      directory: root.path,
    );
    final accountId = activated.owner!.id;
    final snapshot = (await accounts.capture())!;
    final store = MailCredentialStore.fromSnapshot(accounts, snapshot);

    // 写入旧版本 JSON（不含 aliases 字段）
    await materials.write(
      LocalAccountStateStore.mailCredentialKey(accountId),
      '{"email":"20260005@buaa.edu.cn","password":"legacy-app-password"}',
    );
    final loaded = await store.read();
    expect(
      loaded,
      const MailCredential(
        email: '20260005@buaa.edu.cn',
        password: 'legacy-app-password',
        aliases: [],
      ),
    );
    expect(loaded!.aliases, isEmpty);
  });

  test('AppSession 冷启动恢复邮箱凭据与别名且退号时清除凭据、Core 内存与 WebView 数据', () async {
    final root = await Directory.systemTemp.createTemp('mail-session-');
    addTearDown(() => root.delete(recursive: true));
    final transport = _MemoryMaterialTransport();
    final materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();
    final accounts = LocalAccountStateStore(materials);
    final state = await accounts.activate(
      '20260002',
      retainSession: true,
      directory: root.path,
    );
    final accountId = state.owner!.id;
    final snap = (await accounts.capture())!;
    await MailCredentialStore.fromSnapshot(accounts, snap).save(
      const MailCredential(
        email: '20260002@buaa.edu.cn',
        password: 'fixture-secret-pwd',
        aliases: ['alias@buaa.edu.cn'],
      ),
    );

    final fakeMail = _RecordingMailService();
    final fakeBridge = FakeBridgeAdapter(
      accountClientFactory: (id, identity) =>
          FakeBridgeSessionClient(accountId: identity)
            ..fakeMailService = fakeMail,
    );
    final session = AppSession(
      configDir: root.path,
      bridge: fakeBridge,
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(session.phase.value, AppPhase.home);
    expect(fakeMail.restoredCredentials, hasLength(1));
    expect(fakeMail.restoredCredentials.single.email, '20260002@buaa.edu.cn');
    expect(fakeMail.restoredCredentials.single.password, 'fixture-secret-pwd');
    expect(fakeMail.restoredCredentials.single.aliases, ['alias@buaa.edu.cn']);

    var webViewCleared = 0;
    session.authenticated!.clearPlatformState = () async {
      webViewCleared++;
    };

    await session.logout();
    expect(fakeMail.clearCalls, 1);
    expect(webViewCleared, 1);
    expect(
      await materials.read(LocalAccountStateStore.mailCredentialKey(accountId)),
      isNull,
    );
  });
}

final class _MemoryMaterialTransport implements SecureMaterialTransport {
  final Map<String, String> _values = <String, String>{};
  bool failDelete = false;

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('simulated keychain delete failure');
    _values.remove(key);
  }
}

final class _RecordingMailService implements MailService {
  MailBindingStatus _status = const MailBindingStatus(
    aliases: [],
    bound: false,
    bindingEpoch: 0,
  );
  final List<({String email, String password, List<String> aliases})>
  restoredCredentials = [];
  int clearCalls = 0;

  @override
  Future<MailBindingStatus> bindingStatus() async => _status;

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) async {
    restoredCredentials.add((
      email: email,
      password: password,
      aliases: List<String>.of(aliases),
    ));
    _status = MailBindingStatus(
      aliases: List<String>.of(aliases),
      bound: true,
      email: email,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  Future<MailBindingStatus> clearCredential() async {
    clearCalls++;
    _status = MailBindingStatus(
      aliases: const [],
      bound: false,
      bindingEpoch: _status.bindingEpoch + 1,
    );
    return _status;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
