import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

class _Transport implements SecureStorageTransport {
  final data = <String, String>{};
  int scans = 0;
  @override
  Future<Map<String, String>> readAll() async {
    scans++;
    return Map.of(data);
  }

  @override
  Future<String?> read(String key) async => data[key];
  @override
  Future<void> write(String key, String value) async {
    data[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    data.remove(key);
  }
}

void main() {
  test('换代仅扫描一次，按学号分发邮箱和助手密钥，保留无关材料', () async {
    final root = await Directory.systemTemp.createTemp();
    addTearDown(() => root.delete(recursive: true));
    await Directory('${root.path}/agenda').create();
    final t = _Transport();
    const old = 'ubaa.material.v2.';
    const id = '12345678901234567890123456789012';
    t.data.addAll({
      'other': 'other',
      '${old}account-state.v1': jsonEncode({
        'owner': {'username': ' A01 ', 'dataId': id},
      }),
      '${old}credentials.com.buaa.ubaa.credentials.v1': 'school-synthetic',
      '${old}mail-credential.v1.$id': jsonEncode({
        'email': 'student@example.invalid',
        'password': 'mail-synthetic',
      }),
      '${old}ai-enabled.v1.$id': '1',
      '${old}ai-profiles.v1.$id': jsonEncode([
        {
          'id': 'demo',
          'name': '测试',
          'model': 'model',
          'baseUrl': 'https://example.invalid',
          'apiKey': 'ai-synthetic',
        },
      ]),
    });
    final storage = SecureStorage(transport: t);
    final values = MemoryPreferenceValues();
    await values.write('flutter.ubaa.preferences.v2.old', '1');
    await values.write('ubaa.diagnostics.v3', 'keep');
    final cut = StorageCutover(storage, values, root.path);
    await cut.ensureEpoch3();
    await cut.ensureEpoch3();
    expect(t.scans, 1);
    expect(t.data.keys.where((k) => k.startsWith(old)), isEmpty);
    expect(t.data['other'], 'other');
    expect(t.data.toString(), isNot(contains('school-synthetic')));
    expect(await values.read('flutter.ubaa.preferences.v2.old'), isNull);
    expect(await values.read('ubaa.diagnostics.v3'), 'keep');
    expect(await Directory('${root.path}/agenda').exists(), isFalse);
    final accounts = LocalAccountStore(storage);
    final other = await accounts.activate('B02', 'b');
    await accounts.attach(other, initialPrefs: {});
    expect(await accounts.secrets.readMail(), isNull);
    await accounts.signOut();
    final first = await accounts.activate('a01', 'first');
    await accounts.attach(first, initialPrefs: {});
    expect((await accounts.secrets.readMail())?.password, 'mail-synthetic');
    expect((await accounts.profiles.load()).single.apiKey, 'ai-synthetic');
    expect(await accounts.profiles.assistantEnabled(), isTrue);
    expect(await storage.read('v2_handoff'), isNull);
    await accounts.signOut();
    final again = await accounts.activate(' A01 ', 'second');
    expect(first.id, again.id);
    expect(accounts.savedAccounts, hasLength(2));
    expect(await accounts.schoolPassword(first.id), 'second');
    expect(await accounts.accountKey(first.id), hasLength(32));
  });

  test('损坏的 v2_handoff 条目被隔离丢弃，不阻断登录也不触发 ephemeral 模式', () async {
    final t = _Transport();
    final storage = SecureStorage(transport: t);
    await storage.write(
      'v2_handoff',
      jsonEncode({
        'poison01': {
          'mail-credential': '{not-valid-json',
          'ai-profiles': jsonEncode([
            {'id': 'bad', 'name': '', 'model': '', 'baseUrl': 'http://bad'},
          ]),
          'ai-enabled': '1',
        },
        'peer02': {'ai-enabled': '0'},
      }),
    );
    final accounts = LocalAccountStore(storage);
    final session = AppSession(
      configDir: 'fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);

    await session.login(
      const LoginInput(username: 'poison01', password: 'pw'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect(accounts.ephemeral, isFalse);
    expect(await accounts.secrets.readMail(), isNull);
    expect(await accounts.profiles.load(), isEmpty);
    expect(await accounts.profiles.assistantEnabled(), isTrue);
    final remaining =
        jsonDecode((await storage.read('v2_handoff'))!) as Map<String, Object?>;
    expect(remaining.containsKey('poison01'), isFalse);
    expect(remaining.containsKey('peer02'), isTrue);
  });

  test('ensureEpoch3 清理所有 v2.4.2 残留文件与 issueScope，且坏旧索引不阻断换代', () async {
    final root = await Directory.systemTemp.createTemp('ubaa_cutover_');
    addTearDown(() => root.delete(recursive: true));
    await Directory('${root.path}/agenda_sync').create();
    for (final name in [
      'ibuaa_device_id',
      '.session.lock',
      '.business_session.lock',
    ]) {
      await File('${root.path}/$name').writeAsString('legacy');
    }
    final t = _Transport();
    const old = 'ubaa.material.v2.';
    t.data['${old}account-state.v1'] = '{corrupt';
    t.data['${old}account-index.v1'] = '[]';
    t.data['${SecureStorage.prefix}v2_handoff'] = 'corrupt-handoff';
    final storage = SecureStorage(transport: t);
    final prefs = MemoryPreferenceValues();
    await prefs.write('ubaa.preferences.old-id.issueScope', 'local-old-1');
    await prefs.write('ubaa.diagnostics.v3', 'keep');

    await StorageCutover(storage, prefs, root.path).ensureEpoch3();

    expect(await prefs.read(StorageCutover.epochKey), '3');
    expect(await Directory('${root.path}/agenda_sync').exists(), isFalse);
    expect(await File('${root.path}/ibuaa_device_id').exists(), isFalse);
    expect(await File('${root.path}/.session.lock').exists(), isFalse);
    expect(await File('${root.path}/.business_session.lock').exists(), isFalse);
    expect(await prefs.read('ubaa.preferences.old-id.issueScope'), isNull);
    expect(await prefs.read('ubaa.diagnostics.v3'), 'keep');
    expect(await storage.read('v2_handoff'), isNull);
  });

  test(
    'accounts_index 载荷损坏不锁死 ephemeral；真实存储 I/O 故障在 bootstrap/login 降级为内存模式',
    () async {
      final corruptTransport = _Transport()
        ..data['${SecureStorage.prefix}accounts_index'] = '{corrupt';
      final caps = await createDefaultSessionPlatformCapabilities(
        configDirectory: '',
        transport: corruptTransport,
        preferences: MemoryPreferenceValues(),
      );
      expect(caps.accountStore.ephemeral, isFalse);
      expect(caps.accountStore.savedAccounts, isEmpty);

      final broken = _FailingReadTransport();
      final accounts = LocalAccountStore(SecureStorage(transport: broken));
      final session = AppSession(
        configDir: 'fixture',
        bridge: FakeBridgeAdapter(),
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      expect(accounts.ephemeral, isTrue);
      expect(session.phase.value, AppPhase.login);
      await session.login(
        const LoginInput(username: 'u1', password: 'pw'),
        triggerStartupRevalidation: false,
      );
      expect(session.phase.value, AppPhase.home);
      expect(accounts.ephemeral, isTrue);
    },
  );

  test(
    'OHOS PluginPreferenceValues.keys 使用空前缀过滤器，移除账号同步清理 issueScope',
    () async {
      final original = SharedPreferencesStorePlatform.instance;
      final fakeStore = _FakeOhosPrefsStore({
        'ubaa.preferences.acc1.issueScope': 'local-1',
        'custom.key': 'v',
      });
      SharedPreferencesStorePlatform.instance = fakeStore;
      addTearDown(() => SharedPreferencesStorePlatform.instance = original);

      final ohosPrefs = PluginPreferenceValues(isOhos: true);
      final keys = await ohosPrefs.keys();
      expect(fakeStore.lastPrefix, '');
      expect(
        keys,
        containsAll(['ubaa.preferences.acc1.issueScope', 'custom.key']),
      );

      final prefs = MemoryPreferenceValues();
      final diagnostics = LocalDiagnostics(storage: prefs);
      final accounts = await savedAccounts();
      final id = accounts.activeAccountId!;
      diagnostics.bindAccount(id);
      await diagnostics.flushed;
      expect(await prefs.read('ubaa.preferences.$id.issueScope'), isNotNull);

      final session = AppSession(
        configDir: 'fixture',
        diagnostics: diagnostics,
        bridge: FakeBridgeAdapter(),
        localAccountStore: accounts,
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      await session.logout(clearAccount: true);
      expect(await prefs.read('ubaa.preferences.$id.issueScope'), isNull);
    },
  );

  test('Android 确认重置清理 accounts 目录、邮件临时目录、小组件与外观投影并立即恢复持久存储', () async {
    final configDir = await Directory.systemTemp.createTemp(
      'ubaa_android_cfg_',
    );
    final tempDir = await Directory.systemTemp.createTemp('ubaa_android_tmp_');
    addTearDown(() async {
      await configDir.delete(recursive: true);
      await tempDir.delete(recursive: true);
    });
    final staleAccountDir = await Directory(
      '${configDir.path}/accounts/old-id',
    ).create(recursive: true);
    await File('${staleAccountDir.path}/cache.sqlite').writeAsString('stale');
    final mailTmp = await createMailTemporaryDirectory(root: tempDir);
    await File('${mailTmp.path}/attach.bin').writeAsString('tmp');

    final persistent = _Transport();
    final prefs = MemoryPreferenceValues();
    await DevicePreferences(values: prefs).writeAccent('teal');
    var androidDeleteAllCalls = 0;
    var platformCleared = false;

    final accounts = LocalAccountStore.ephemeral(
      persistentStorage: SecureStorage(transport: persistent),
      resetAndroid: () async {
        androidDeleteAllCalls++;
        await DevicePreferences(values: prefs).clearMirror();
      },
    );
    final session = AppSession(
      configDir: configDir.path,
      temporaryDirectory: tempDir,
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    session.clearPlatformState = (clearData) async {
      if (clearData) platformCleared = true;
    };
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    expect(accounts.ephemeral, isTrue);

    await session.resetConfirmedAndroidStorage();

    expect(androidDeleteAllCalls, 1);
    expect(platformCleared, isTrue);
    expect(accounts.ephemeral, isFalse);
    expect(accounts.resetAndroid, isNull);
    expect(await Directory('${configDir.path}/accounts').exists(), isFalse);
    expect(await mailTmp.exists(), isFalse);
    expect(await DevicePreferences(values: prefs).readAccent(), isNull);

    await session.login(
      const LoginInput(username: '20260055', password: 'pw-ok'),
      triggerStartupRevalidation: false,
    );
    expect(session.phase.value, AppPhase.home);
    expect(accounts.ephemeral, isFalse);
    expect(
      persistent.data.keys,
      contains('${SecureStorage.prefix}accounts_index'),
    );
  });
}

final class _FailingReadTransport implements SecureStorageTransport {
  @override
  Future<Map<String, String>> readAll() async => throw StateError('io');
  @override
  Future<String?> read(String key) async => throw StateError('io');
  @override
  Future<void> write(String key, String value) async => throw StateError('io');
  @override
  Future<void> delete(String key) async => throw StateError('io');
}

final class _FakeOhosPrefsStore extends SharedPreferencesStorePlatform {
  _FakeOhosPrefsStore(this.values);
  final Map<String, Object> values;
  String? lastPrefix;

  @override
  Future<Map<String, Object>> getAllWithParameters(
    GetAllParameters parameters,
  ) async {
    lastPrefix = parameters.filter.prefix;
    return {
      for (final e in values.entries)
        if (e.key.startsWith(parameters.filter.prefix)) e.key: e.value,
    };
  }

  @override
  Future<bool> clear() async => true;
  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async => true;
  @override
  Future<Map<String, Object>> getAll() async => Map.of(values);
  @override
  Future<bool> remove(String key) async {
    values.remove(key);
    return true;
  }

  @override
  Future<bool> setValue(String valueType, String key, Object value) async {
    values[key] = value;
    return true;
  }
}
