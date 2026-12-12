import 'dart:io';

import 'package:test/test.dart';
import 'package:ubaa_platform/shared_accounts.dart';

AiProfile _profile({
  String id = '',
  String name = '合成服务',
  String url = 'https://example.invalid/v1',
  String key = 'fixture-secret',
  bool fullAccess = false,
}) => AiProfile(
  id: id,
  name: name,
  baseUrl: url,
  model: 'fixture-model',
  apiKey: key,
  fullAccess: fullAccess,
);

void main() {
  late Directory root;
  late _Transport transport;
  late SecureMaterialStore materials;
  late SecureLocalAccountStore accounts;
  late LocalAccount account;
  late AiProfileStore store;
  final unavailable = throwsA(isA<SecureMaterialException>());
  final conflict = throwsA(isA<LocalAccountConflict>());

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ubaa_ai_profiles_');
    transport = _Transport();
    materials = SecureMaterialStore(
      transport: transport,
      coordinator: MaterialCoordinator(directory: root),
    );
    await materials.probe();
    accounts = SecureLocalAccountStore(materials);
    account = (await accounts.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
    await accounts.cacheKey(account);
    store = AiProfileStore(materials, account.id);
  });
  tearDown(() => root.delete(recursive: true));

  test('新建生成独立 ID，保存和选择均前置，删除后顺延并可清空', () async {
    expect(await store.load(), isEmpty);
    await store.save(_profile(name: '甲'));
    final first = (await store.load()).single;
    expect(first.id, isNotEmpty);
    expect(first.fullAccess, isFalse);
    await store.save(_profile(name: '乙', key: 'fixture-b'));
    final second = (await store.load()).first;
    expect(second.id, isNot(first.id));
    await store.select(first.id);
    expect((await store.load()).map((e) => e.id), [first.id, second.id]);
    await store.save(
      _profile(id: second.id, name: '丙', key: '', fullAccess: true),
    );
    final profiles = await AiProfileStore(materials, account.id).load();
    expect(profiles.map((e) => e.name), ['丙', '甲']);
    expect(profiles.first.id, second.id);
    expect(profiles.first.apiKey, 'fixture-b');
    expect(profiles.first.fullAccess, isTrue);
    await store.delete(second.id);
    expect((await store.load()).single.id, first.id);
    await expectLater(store.save(second), unavailable);
    await expectLater(store.select(second.id), unavailable);
    await store.clear();
    expect(await store.load(), isEmpty);
    expect(
      transport.values.values.any((v) => v.contains('fixture-secret')),
      isFalse,
    );
  });

  test('同一主机的路径改变也必须换密钥并重置完全访问', () async {
    await store.save(_profile(fullAccess: true));
    final saved = (await store.load()).single;
    const changed = 'https://example.invalid/v2';
    for (final key in ['', saved.apiKey, '  ${saved.apiKey}  ']) {
      await expectLater(
        store.save(_profile(id: saved.id, url: changed, key: key)),
        unavailable,
      );
    }
    final unchanged = (await store.load()).single;
    expect(unchanged.baseUrl, saved.baseUrl);
    expect(unchanged.fullAccess, isTrue);
    await store.save(
      _profile(
        id: saved.id,
        url: changed,
        key: 'fixture-new',
        fullAccess: true,
      ),
    );
    final updated = (await store.load()).single;
    expect(updated.baseUrl, changed);
    expect(updated.apiKey, 'fixture-new');
    expect(updated.fullAccess, isFalse);
    await store.delete(saved.id);
    expect(await materials.read('ai-profiles.v1.${account.id}'), isNull);
  });

  test('无效地址、空密钥或超长配置不会覆盖已保存的服务', () async {
    await store.save(_profile());
    for (final url in [
      'http://example.invalid',
      'https://user@example.invalid',
      'https://example.invalid/?key=fixture',
      'https://example.invalid/#fragment',
    ]) {
      await expectLater(store.save(_profile(url: url)), unavailable);
    }
    await expectLater(store.save(_profile(key: ' ')), unavailable);
    await expectLater(store.save(_profile(key: 'x' * 65536)), unavailable);
    expect((await store.load()).single.apiKey, 'fixture-secret');
  });

  test('不同实例并发保存不会互相覆盖，恢复发布后仍可使用', () async {
    await Future.wait([
      store.save(_profile(name: '甲')),
      AiProfileStore(materials, account.id).save(_profile(name: '乙')),
    ]);
    await accounts.refreshIfCurrent((await accounts.capture())!);
    expect(
      (await store.load()).map((e) => e.name),
      unorderedEquals(['甲', '乙']),
    );
  });

  test('切换账号后阻止旧页面访问，未记住密码的登录也可独立保存', () async {
    await store.save(_profile());
    final first = (await store.load()).single;
    final other = (await accounts.retain(
      'fixture-b',
      retainSession: false,
    )).account!;
    final otherStore = AiProfileStore(materials, other.id);
    expect(await otherStore.load(), isEmpty);
    await otherStore.save(_profile(key: 'fixture-b-only'));
    await expectLater(store.load(), conflict);
    await expectLater(store.save(_profile()), conflict);
    await expectLater(store.select(first.id), conflict);
    await expectLater(store.delete(first.id), conflict);
    await expectLater(store.clear(), conflict);
    expect((await otherStore.load()).single.apiKey, 'fixture-b-only');
    await accounts.retain('fixture-a', retainSession: true);
    final restored = await AiProfileStore(materials, account.id).load();
    expect(restored.single.id, first.id);
  });

  test('移除后拒绝同一账号的旧页面及新实例重新写入', () async {
    await store.save(_profile());
    await accounts.removeAccount(account.id);
    await expectLater(store.save(_profile()), conflict);
    await expectLater(
      AiProfileStore(materials, account.id).save(_profile()),
      conflict,
    );
    expect(await materials.read('ai-profiles.v1.${account.id}'), isNull);
  });

  test('普通登出后重新登录可读原配置，清除后相同别名的旧页面不能写回', () async {
    await store.save(_profile());
    await accounts.signOut();
    await accounts.retain('fixture-a', retainSession: true);
    final current = AiProfileStore(materials, account.id);
    expect((await current.load()).single.apiKey, 'fixture-secret');
    await accounts.revokeBinding(await accounts.capture());
    await accounts.resetAccountCacheKey(account.id);
    await accounts.retain('fixture-a', retainSession: true);
    await expectLater(current.save(_profile()), conflict);
    expect(await AiProfileStore(materials, account.id).load(), isEmpty);
  });

  test('损坏配置不覆盖原件，异常和对象描述不泄露明文，允许明确清除', () async {
    final key = 'ai-profiles.v1.${account.id}';
    final profile = _profile();
    expect('$profile', isNot(contains(profile.apiKey)));
    expect('$profile', isNot(contains(profile.baseUrl)));
    expect('$store', isNot(contains(account.id)));
    for (final raw in ['{fixture-secret', '[{"apiKey":"fixture-secret"}]']) {
      await materials.write(key, raw);
      await expectLater(
        store.load(),
        throwsA(
          isA<SecureMaterialException>().having(
            (e) => '$e',
            '异常',
            isNot(contains('fixture-secret')),
          ),
        ),
      );
      await expectLater(store.save(profile), unavailable);
      expect(await materials.read(key), raw);
    }
    await store.clear();
    expect(await materials.read(key), isNull);
  });

  test('安全存储不可用时拒绝读写，不回退到其他存储', () async {
    final unprobed = SecureMaterialStore(
      transport: transport,
      coordinator: materials.coordinator,
    );
    final blocked = AiProfileStore(unprobed, account.id);
    await expectLater(blocked.load(), unavailable);
    await expectLater(blocked.save(_profile()), unavailable);
    expect(await store.load(), isEmpty);
  });

  test('普通登出保留模型设置，重置缓存密钥时清除设置并保留账号别名', () async {
    final key = 'ai-profiles.v1.${account.id}';
    await materials.write(key, 'fixture-a');
    await accounts.signOut();
    expect(await materials.read(key), 'fixture-a');
    await accounts.resetAccountCacheKey(account.id);
    expect(await materials.read(key), isNull);
    expect((await accounts.read())!.account!.id, account.id);
  });

  test('移除非当前账号时只删除该账号的模型设置', () async {
    final other = (await accounts.retain(
      'fixture-b',
      retainSession: false,
    )).account!;
    final a = 'ai-profiles.v1.${account.id}';
    final b = 'ai-profiles.v1.${other.id}';
    await materials.write(a, 'fixture-a');
    await materials.write(b, 'fixture-b');
    await accounts.removeAccount(account.id);
    expect(await materials.read(a), isNull);
    expect(await materials.read(b), 'fixture-b');
  });

  test('启动恢复处理被中断的账号删除时一并删除模型设置', () async {
    final key = 'ai-profiles.v1.${account.id}';
    await materials.write(key, 'fixture-a');
    transport.failDelete = true;
    await expectLater(
      accounts.removeAccount(account.id),
      throwsA(isA<SecureMaterialException>()),
    );
    transport.failDelete = false;
    expect(
      await accounts.reconcileForStartup(),
      MaterialTransactionRecovery.reset,
    );
    expect(await materials.read(key), isNull);
    expect((await accounts.read())!.account, isNull);
  });
}

final class _Transport implements SecureMaterialTransport {
  final values = <String, String>{};
  bool failDelete = false;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('合成删除失败');
    values.remove(key);
  }
}
