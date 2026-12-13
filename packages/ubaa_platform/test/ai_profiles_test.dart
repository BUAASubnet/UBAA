import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:ubaa_platform/shared_accounts.dart';

AiProfile _profile({
  String id = '',
  String name = '合成服务',
  String url = 'https://example.invalid/v1',
  String key = 'fixture-secret',
  bool fullAccess = false,
  bool campusAccess = false,
}) => AiProfile(
  id: id,
  name: name,
  baseUrl: url,
  model: 'fixture-model',
  apiKey: key,
  fullAccess: fullAccess,
  campusAccess: campusAccess,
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

  test('总开关按账号单独保存，切换不改写档案，清除账号同时清掉选择', () async {
    expect(await store.assistantEnabled(), isFalse);
    await store.save(_profile());
    expect(await store.assistantEnabled(), isTrue);
    final slot = SecureLocalAccountStore.aiProfilesKey(account.id);
    final value = await materials.read(slot);
    await store.setAssistantEnabled(false);
    expect(
      await AiProfileStore(materials, account.id).assistantEnabled(),
      isFalse,
    );
    expect(await materials.read(slot), value);
    await accounts.signOut();
    await accounts.retain('fixture-a', retainSession: true);
    final rebound = AiProfileStore(materials, account.id);
    expect(await rebound.assistantEnabled(), isFalse);
    await rebound.setAssistantEnabled(true);
    expect(await materials.read(slot), value);
    await accounts.signOut();
    await accounts.resetAccountCacheKey(account.id);
    await accounts.retain('fixture-a', retainSession: true);
    expect(
      await AiProfileStore(materials, account.id).assistantEnabled(),
      isFalse,
    );
  });

  test('旧版全部权限不包含自主办理，读取和重排保留配置但不能代为授权', () async {
    final slot = SecureLocalAccountStore.aiProfilesKey(account.id);
    final old = jsonEncode([
      for (final id in ['a', 'b'])
        {
          'id': id,
          'name': '合成服务$id',
          'model': 'fixture-model',
          'baseUrl': 'https://example.invalid/v1',
          'apiKey': 'fixture-$id',
          'fullAccess': true,
          if (id == 'a') 'campusAccess': true,
        },
    ]);
    await materials.write(slot, old);
    final bound = await store.loadBound();
    expect(bound.profiles.every((e) => !e.fullAccess), isTrue);
    expect(bound.profiles.first.campusAccess, isTrue);
    expect(await materials.read(slot), old);
    await store.select('b');
    await store.save(_profile(id: 'b', name: '新名称', key: ''));
    final saved = await AiProfileStore(materials, account.id).load();
    expect(saved.map((p) => p.id), ['b', 'a']);
    expect(saved.map((p) => p.apiKey), ['fixture-b', 'fixture-a']);
    expect(saved.every((p) => !p.fullAccess), isTrue);
    await store.save(_profile(id: 'b', key: '', fullAccess: true));
    final again = AiProfileStore(materials, account.id);
    expect((await again.loadBound()).profiles.map((p) => p.fullAccess), [
      true,
      false,
    ]);
    await again.save(_profile(id: 'b', key: ''));
    expect((await store.loadBound()).profiles.first.fullAccess, isFalse);
  });

  test('本机服务允许免密钥，模拟中继仍仅接受指定端口的 IPv4 回环原点', () async {
    const local = 'http://127.0.0.1:3210';
    await store.save(_profile(url: local, key: ''));
    expect((await store.loadBound()).profiles.single.baseUrl, local);
    for (final address in ['http://localhost:3210', '$local/v1']) {
      final save = store.save(_profile(url: address, key: ''));
      if (const bool.fromEnvironment('UBAA_UX_SIM')) {
        await expectLater(save, unavailable);
      } else {
        await save;
        expect((await store.load()).first.apiKey, isEmpty);
      }
    }
    for (final invalid in [
      'http://127.0.0.1:0',
      '$local?x',
      'http://user@127.0.0.1:3210',
      'http://example.invalid:3210',
    ]) {
      await expectLater(store.save(_profile(url: invalid)), unavailable);
    }
  });

  test('模型请求与读取密钥使用同一代次，重新登录不能给旧助手换绑', () async {
    await store.save(_profile());
    final original = (await accounts.capture())!;
    final request = await store.loadBound();
    expect(request.binding.generation, original.state.generation);
    expect(request.binding.account.id, account.id);
    expect(request.profiles.single.name, '合成服务');
    await accounts.signOut();
    await accounts.retain(account.username, retainSession: false);
    await expectLater(request.binding.validate(), conflict);
    await expectLater(store.loadBound(), conflict);
    final fresh = AiProfileStore(materials, account.id);
    final next = await fresh.loadBound();
    expect(next.binding.generation, isNot(original.state.generation));
    expect(next.binding.snapshot.state.canRestore, isFalse);
  });

  test('个人记忆复用当前账号缓存密钥，不读取模型配置，不续接显式重登', () async {
    final original = await accounts.cacheKey(account);
    transport.reads.clear();
    late List<int> borrowed;
    await store.withMemoryKey((binding, key) async {
      borrowed = key;
      expect(key, original);
      expect(binding.account.id, account.id);
      expect(
        transport.reads.any((key) => key.contains('ai-profiles')),
        isFalse,
      );
    });
    original.fillRange(0, original.length, 0);
    expect(borrowed, everyElement(0));
    await accounts.signOut();
    await accounts.retain(account.username, retainSession: true);
    await expectLater(
      store.withMemoryKey((_, _) async => fail('旧账号不能接收新密钥')),
      conflict,
    );
  });

  test('核对历史归属只读账号索引，另一实例撤销后拒绝旧助手', () async {
    final peer = SecureMaterialStore(
      transport: transport,
      coordinator: MaterialCoordinator(directory: root),
    );
    await peer.probe();
    final other = SecureLocalAccountStore(peer);
    await materials.write(
      SecureLocalAccountStore.aiProfilesKey(account.id),
      '{',
    );
    transport.reads.clear();
    await store.validateOwner();
    expect(transport.reads, ['ubaa.material.v2.account-index.v1']);
    await other.refreshIfCurrent((await other.capture())!);
    await store.validateOwner();
    await other.signOut();
    await expectLater(store.validateOwner(), conflict);
    await other.retain(account.username, retainSession: true);
    await expectLater(store.validateOwner(), conflict);
  });

  test('持续校园外发许可独立于全部权限，只对当前账号和接收方生效，切换与改址重置', () async {
    await store.save(_profile(fullAccess: true));
    final first = (await store.load()).single;
    expect(first.campusAccess, isFalse);
    await store.save(_profile(id: first.id, campusAccess: true));
    expect(
      (await AiProfileStore(materials, account.id).load()).first.campusAccess,
      isTrue,
    );
    await store.save(_profile(id: first.id));
    expect((await store.load()).first.campusAccess, isFalse);
    await store.save(_profile(id: first.id, campusAccess: true));
    await store.save(_profile(name: '乙'));
    final other = (await store.load()).first;
    expect((await store.load()).every((p) => !p.campusAccess), isTrue);
    await store.save(_profile(id: other.id, campusAccess: true));
    await store.select(first.id);
    await store.select(other.id);
    expect((await store.load()).first.campusAccess, isFalse);
    await store.save(_profile(id: other.id, campusAccess: true));
    await store.save(
      _profile(
        id: other.id,
        url: 'https://new.invalid',
        key: 'new-fixture',
        campusAccess: true,
      ),
    );
    expect((await store.load()).first.campusAccess, isFalse);
  });
  test('新建和主动选择前置，编辑备用服务不切换，删除后顺延并可清空', () async {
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
    expect(profiles.map((e) => e.name), ['甲', '丙']);
    expect(profiles.first.id, first.id);
    expect(profiles.last.id, second.id);
    expect(profiles.last.apiKey, 'fixture-b');
    expect(profiles.last.fullAccess, isTrue);
    await store.select(second.id);
    expect((await store.load()).first.id, second.id);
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

  test('更换中间服务地址只替换原位置，当前服务和末项均不变', () async {
    for (final name in ['甲', '乙', '丙']) {
      await store.save(_profile(name: name));
    }
    final before = await store.load();
    await store.save(
      _profile(
        id: before[1].id,
        name: '备用',
        url: 'https://other.invalid',
        key: 'fixture-new',
        fullAccess: true,
      ),
    );
    expect(store.accountId, account.id);
    final after = await store.load();
    expect(after.map((p) => p.name), ['丙', '备用', '甲']);
    expect(after.first.id, before.first.id);
    expect(after.last.id, before.last.id);
    expect(after[1].id, isNot(before[1].id));
    expect(after[1].fullAccess, isFalse);
    await expectLater(store.select(before[1].id), unavailable);
  });

  test('同一主机的路径改变也必须换密钥、换服务 ID 并重置完全访问', () async {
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
    expect(unchanged.id, saved.id);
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
    expect(updated.id, isNot(saved.id));
    expect(updated.baseUrl, changed);
    expect(updated.apiKey, 'fixture-new');
    expect(updated.fullAccess, isFalse);
    await expectLater(store.select(saved.id), unavailable);
    await expectLater(store.delete(saved.id), unavailable);
    await expectLater(store.save(saved), unavailable);
    await store.delete(updated.id);
    expect(await store.load(), isEmpty);
  });

  test('清空配置中断时，启动恢复保留账号和业务缓存密钥', () async {
    final key = await accounts.cacheKey(account);
    await store.save(_profile());
    transport.failProfileMutation = true;
    await expectLater(store.clear(), unavailable);
    transport.failProfileMutation = false;
    expect(
      await accounts.reconcileForStartup(),
      MaterialTransactionRecovery.reconciled,
    );
    expect((await accounts.read())!.account?.id, account.id);
    expect(await accounts.cacheKey(account), key);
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

  test('显式绑定以签发时的账号快照为准，首次读取前重登也会失效', () async {
    await store.save(_profile());
    await accounts.retain(account.username, retainSession: false);
    final binding = await accounts.bindSnapshot(
      (await accounts.capture())!,
      requireRestore: false,
    );
    final current = AiProfileStore.fromBinding(binding);
    final unopened = AiProfileStore.fromBinding(binding);
    expect(current.accountId, account.id);
    expect((await current.load()).single.name, '合成服务');
    await expectLater(store.load(), conflict);
    await accounts.retain(account.username, retainSession: true);
    await expectLater(unopened.load(), conflict);
    await expectLater(current.clear(), conflict);
    expect(await AiProfileStore(materials, account.id).load(), hasLength(1));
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
    await expectLater(store.validateOwner(), conflict);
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
    await expectLater(store.load(), conflict);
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
    expect(await store.load(), isEmpty);
    expect(await materials.read(key), isNot(contains('fixture-secret')));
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

  test('普通登出保留模型设置，清除账号数据时只保留别名', () async {
    final key = 'ai-profiles.v1.${account.id}';
    final sync = SecureLocalAccountStore.aiSyncKey(account.id);
    await store.saveVerifiedSyncCode(null, 'a' * 64);
    await materials.write(key, 'fixture-a');
    await accounts.signOut();
    expect(await materials.read(key), 'fixture-a');
    expect(await materials.read(sync), 'a' * 64);
    await expectLater(store.syncCode(), conflict);
    transport.deleted.clear();
    await accounts.resetAccountCacheKey(account.id);
    expect(
      transport.deleted.where((name) => name.endsWith('.${account.id}')),
      unorderedEquals([
        'ubaa.material.v2.$key',
        'ubaa.material.v2.$sync',
        'ubaa.material.v2.cache-key.${account.id}',
      ]),
    );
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

  test('删除本机账号一并销毁独立同步密钥', () async {
    final key = 'ai-sync.v1.${account.id}';
    await materials.write(key, 'fixture-sync');
    await accounts.removeAccount(account.id);
    expect(await materials.read(key), isNull);
  });

  test('启动恢复处理被中断的账号删除时一并删除模型设置', () async {
    final key = 'ai-profiles.v1.${account.id}';
    await materials.write(key, 'fixture-a');
    await store.saveVerifiedSyncCode(null, 'c' * 64);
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
    expect(
      await materials.read(SecureLocalAccountStore.aiSyncKey(account.id)),
      isNull,
    );
    expect((await accounts.read())!.account, isNull);
  });
}

final class _Transport implements SecureMaterialTransport {
  final values = <String, String>{};
  final reads = <String>[];
  final deleted = <String>[];
  bool failDelete = false;
  bool failProfileMutation = false;

  @override
  Future<String?> read(String key) async {
    reads.add(key);
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    values[key] = value;
    if (failProfileMutation && key.contains('ai-profiles.')) {
      throw StateError('合成写入中断');
    }
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('合成删除失败');
    deleted.add(key);
    values.remove(key);
    if (failProfileMutation && key.contains('ai-profiles.')) {
      throw StateError('合成删除中断');
    }
  }
}
