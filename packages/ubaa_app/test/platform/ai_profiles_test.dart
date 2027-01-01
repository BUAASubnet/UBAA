import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';
import 'package:ubaa_app/ai_endpoint.dart';
import 'package:ubaa_app/shared_accounts.dart';

AiProfile _profile({
  String id = '',
  String name = '合成服务',
  String url = 'https://example.invalid/v1',
  String key = 'fixture-secret',
  String model = 'fixture-model',
  AiProtocol protocol = AiProtocol.openAiChat,
  AiDialect? dialect,
}) => AiProfile(
  consentConfirmed: true,
  id: id,
  name: name,
  baseUrl: url,
  model: model,
  protocol: protocol,
  dialect: dialect,
  apiKey: key,
);

void main() {
  late Directory root;
  late _Transport transport;
  late SecureMaterialStore materials;
  late LocalAccountStateStore accounts;
  late LocalAccount account;
  late AiProfileStore store;
  final unavailable = throwsA(isA<SecureMaterialException>());
  final conflict = throwsA(isA<LocalAccountConflict>());

  setUp(() async {
    root = await Directory.systemTemp.createTemp('ubaa_ai_profiles_');
    transport = _Transport();
    materials = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await materials.probe();
    accounts = LocalAccountStateStore(materials);
    account = (await accounts.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
    await accounts.cacheKey(account);
    store = AiProfileStore(materials, account.id);
  });
  tearDown(() => root.delete(recursive: true));

  test('联网搜索降级按连接保存，旧配置默认开启，重复通知不写入', () async {
    final slot = LocalAccountStateStore.aiProfilesKey(account.id);
    await store.save(_profile());
    final original = (await store.load()).single;
    expect(original.webSearchDisabled, isFalse);
    expect(await materials.read(slot), isNot(contains('webSearchDisabled')));
    await store.save(_profile(id: original.id, name: '新名称', key: ''));
    await store.save(_profile());
    await store.recordWebSearchDisabled(original);
    final profiles = await AiProfileStore(materials, account.id).load();
    expect(profiles.map((p) => p.webSearchDisabled), [false, true]);
    expect(profiles.last.name, '新名称');
    expect(
      jsonDecode((await materials.read(slot))!).last['webSearchDisabled'],
      isTrue,
    );
    await store.save(_profile(id: original.id, name: '再改名', key: ''));
    expect((await store.load()).last.webSearchDisabled, isTrue);
    transport.failProfileMutation = true;
    await store.recordWebSearchDisabled(original);
    await accounts.signOut();
    await expectLater(store.recordWebSearchDisabled(original), conflict);
  });

  for (final change in ['模型', '地址', '密钥', '方言', '协议']) {
    test('更换$change后重置联网搜索并拒绝旧连接的降级事件', () async {
      const probe = (
        streaming: AiSupport.supported,
        tools: AiSupport.supported,
        vision: AiSupport.supported,
        reasoning: AiSupport.unknown,
        nonStreaming: false,
      );
      await store.save(_profile());
      final original = (await store.load()).single;
      await store.recordWebSearchDisabled(original);
      await store.save(
        AiProfile(
          id: original.id,
          name: original.name,
          model: change == '模型' ? 'other' : original.model,
          baseUrl: change == '地址' ? 'https://other.invalid' : original.baseUrl,
          apiKey: change == '密钥' || change == '地址' ? 'new-key' : '',
          dialect: change == '方言' ? AiDialect.deepSeek : original.dialect,
          protocol: change == '协议' ? AiProtocol.anthropic : original.protocol,
          probe: change == '协议' ? probe : null,
        ),
      );
      await store.recordWebSearchDisabled(original);
      expect((await store.load()).single.webSearchDisabled, isFalse);
    });
  }

  test('自动探测切换协议时清除旧协议的联网搜索降级状态', () async {
    const probe = (
      streaming: AiSupport.supported,
      tools: AiSupport.supported,
      vision: AiSupport.supported,
      reasoning: AiSupport.unknown,
      nonStreaming: false,
    );
    await store.save(_profile(protocol: AiProtocol.openAiChat));
    final original = (await store.load()).single;
    await store.recordWebSearchDisabled(original);
    expect((await store.load()).single.webSearchDisabled, isTrue);
    await store.recordProbe(
      original,
      probe,
      protocol: AiProtocol.openAiResponses,
    );
    final updated = (await store.load()).single;
    expect(updated.protocol, AiProtocol.openAiResponses);
    expect(updated.webSearchDisabled, isFalse);
  });

  test('同一地址切换协议后，保留密钥但清除原探测并拒绝迟到结果', () async {
    const probe = (
      streaming: AiSupport.supported,
      tools: AiSupport.unsupported,
      vision: AiSupport.supported,
      reasoning: AiSupport.unknown,
      nonStreaming: false,
    );
    await store.save(_profile());
    final original = (await store.load()).single;
    await store.recordProbe(original, probe);
    expect((await store.load()).single.probe, probe);
    await store.save(
      AiProfile(
        id: original.id,
        name: original.name,
        baseUrl: original.baseUrl,
        model: original.model,
        apiKey: '',
        protocol: AiProtocol.openAiResponses,
      ),
    );
    await store.recordProbe(original, probe);
    final updated = (await store.load()).single;
    expect(updated.protocol, AiProtocol.openAiResponses);
    expect(updated.apiKey, original.apiKey);
    expect(updated.probe, isNull);
  });

  test('总开关按账号单独保存，切换不改写档案，清除账号同时清掉选择', () async {
    expect(await store.assistantEnabled(), isFalse);
    expect(await store.assistantPreference(), (
      enabled: false,
      explicitlyDisabled: false,
    ));
    await store.save(_profile());
    expect(await store.assistantEnabled(), isTrue);
    expect(await store.assistantPreference(), (
      enabled: true,
      explicitlyDisabled: false,
    ));
    final slot = LocalAccountStateStore.aiProfilesKey(account.id);
    final value = await materials.read(slot);
    await store.setAssistantEnabled(false);
    expect(
      await AiProfileStore(materials, account.id).assistantEnabled(),
      isFalse,
    );
    expect(await AiProfileStore(materials, account.id).assistantPreference(), (
      enabled: false,
      explicitlyDisabled: true,
    ));
    expect(await materials.read(slot), value);
    await accounts.signOut();
    await accounts.retain('fixture-a', retainSession: true);
    final rebound = AiProfileStore(materials, account.id);
    expect(await rebound.assistantEnabled(), isFalse);
    expect(await rebound.assistantPreference(), (
      enabled: false,
      explicitlyDisabled: true,
    ));
    await rebound.setAssistantEnabled(true);
    expect(await rebound.assistantPreference(), (
      enabled: true,
      explicitlyDisabled: false,
    ));
    expect(await materials.read(slot), value);
    await accounts.signOut();
    await accounts.removeAccount(account.id);
    account = (await accounts.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
    expect(
      await AiProfileStore(materials, account.id).assistantEnabled(),
      isFalse,
    );
    expect(await AiProfileStore(materials, account.id).assistantPreference(), (
      enabled: false,
      explicitlyDisabled: false,
    ));
  });

  test('旧字段不影响连接，重排不代为授权，升级只标记当前服务', () async {
    final slot = LocalAccountStateStore.aiProfilesKey(account.id);
    final old = jsonEncode([
      for (final id in ['a', 'b'])
        {
          'id': id,
          'name': '合成服务$id',
          'model': 'fixture-model',
          'baseUrl': 'https://example.invalid/v1',
          'apiKey': 'fixture-$id',
          'dataAccess': 'legacy',
          'autonomousWrites': true,
          'probe': {'streaming': true, 'tools': true, 'nonStreaming': false},
          if (id == 'a') 'campusAccess': true,
        },
    ]);
    await materials.write(slot, old);
    final bound = await store.loadBound();
    expect(bound.profiles.every((item) => !item.consentConfirmed), isTrue);
    expect(bound.profiles.first.probe?.tools, AiSupport.supported);
    expect(await materials.read(slot), old);
    await store.select('b');
    await store.save(_profile(id: 'b', name: '新名称', key: ''));
    final saved = await AiProfileStore(materials, account.id).load();
    expect(saved.map((p) => p.id), ['b', 'a']);
    expect(saved.map((p) => p.apiKey), ['fixture-b', 'fixture-a']);
    expect(saved.map((item) => item.consentConfirmed), [true, false]);
    expect(saved.first.model, 'fixture-model');
    expect(saved.first.baseUrl, 'https://example.invalid/v1');
    expect(saved.first.probe?.streaming, AiSupport.supported);
    final raw = (await materials.read(slot))!;
    expect('consentConfirmed'.allMatches(raw), hasLength(1));
    for (final key in ['dataAccess', 'autonomousWrites', 'campusAccess']) {
      expect(raw, isNot(contains(key)));
    }
  });

  test('本机服务允许免密钥，外部 HTTP 需提供密钥，拒绝非法地址', () async {
    const local = 'http://127.0.0.1:3210';
    await store.save(_profile(url: local, key: ''));
    expect((await store.loadBound()).profiles.single.baseUrl, local);
    for (final address in ['http://localhost:3210', '$local/v1']) {
      await store.save(_profile(url: address, key: ''));
      expect((await store.load()).first.apiKey, isEmpty);
    }
    const remoteHttp = 'http://example.invalid:3210';
    await expectLater(
      store.save(_profile(url: remoteHttp, key: '')),
      unavailable,
    );
    await store.save(_profile(url: remoteHttp, key: 'fixture-http-secret'));
    expect((await store.load()).first.baseUrl, remoteHttp);
    for (final invalid in [
      'http://127.0.0.1:0',
      '$local?x',
      'http://user@127.0.0.1:3210',
      'ftp://example.invalid:3210',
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

  test('绑定当前账号代次不读取缓存密钥或模型配置，显式重登后旧绑定失效', () async {
    final original = (await accounts.capture())!;
    transport.reads.clear();
    final binding = await store.bindOwner();
    expect(binding.account.id, account.id);
    expect(binding.generation, original.state.generation);
    expect(transport.reads, isNot(contains(contains('cache-key'))));
    expect(transport.reads, isNot(contains(contains('ai-profiles'))));
    await accounts.signOut();
    await accounts.retain(account.username, retainSession: true);
    await expectLater(binding.validate(), conflict);
    await expectLater(store.bindOwner(), conflict);
  });

  test('核对历史归属只读账号索引，另一实例撤销后拒绝旧助手', () async {
    final peer = SecureMaterialStore(
      transport: transport,
      configDirectory: root.path,
    );
    await peer.probe();
    final other = LocalAccountStateStore(peer);
    await materials.write(
      LocalAccountStateStore.aiProfilesKey(account.id),
      '{',
    );
    transport.reads.clear();
    await store.validateOwner();
    expect(transport.reads, ['ubaa.material.v2.account-state.v1']);
    await other.retain(account.username, retainSession: true);
    await expectLater(store.validateOwner(), conflict);
    await other.signOut();
    await expectLater(store.validateOwner(), conflict);
    await other.retain(account.username, retainSession: true);
    await expectLater(store.validateOwner(), conflict);
  });

  test('新建和主动选择前置，编辑备用服务不切换，删除后顺延并可清空', () async {
    expect(await store.load(), isEmpty);
    await store.save(_profile(name: '甲'));
    final first = (await store.load()).single;
    expect(first.id, isNotEmpty);
    expect(first.consentConfirmed, isTrue);
    await store.save(_profile(name: '乙', key: 'fixture-b'));
    final second = (await store.load()).first;
    expect(second.id, isNot(first.id));
    await store.select(first.id);
    expect((await store.load()).map((e) => e.id), [first.id, second.id]);
    await store.save(_profile(id: second.id, name: '丙', key: ''));
    final profiles = await AiProfileStore(materials, account.id).load();
    expect(profiles.map((e) => e.name), ['甲', '丙']);
    expect(profiles.first.id, first.id);
    expect(profiles.last.id, second.id);
    expect(profiles.last.apiKey, 'fixture-b');
    expect(profiles.last.consentConfirmed, isTrue);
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
      ),
    );
    expect(store.accountId, account.id);
    final after = await store.load();
    expect(after.map((p) => p.name), ['丙', '备用', '甲']);
    expect(after.first.id, before.first.id);
    expect(after.last.id, before.last.id);
    expect(after[1].id, isNot(before[1].id));
    expect(after[1].consentConfirmed, isTrue);
    await expectLater(store.select(before[1].id), unavailable);
  });

  test('同一主机的路径改变也必须换密钥、换服务 ID ', () async {
    await store.save(_profile());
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
    expect(unchanged.consentConfirmed, isTrue);
    await store.save(_profile(id: saved.id, url: changed, key: 'fixture-new'));
    final updated = (await store.load()).single;
    expect(updated.id, isNot(saved.id));
    expect(updated.baseUrl, changed);
    expect(updated.apiKey, 'fixture-new');
    expect(updated.consentConfirmed, isTrue);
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
    expect(await accounts.reconcileForStartup(), isNull);
    expect((await accounts.read())!.account?.id, account.id);
    expect(await accounts.cacheKey(account), key);
  });

  test('无效地址、空密钥或超长配置不会覆盖已保存的服务', () async {
    await store.save(_profile());
    for (final url in [
      'ftp://example.invalid',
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

  test('不同实例并发保存不会互相覆盖', () async {
    await Future.wait([
      store.save(_profile(name: '甲')),
      AiProfileStore(materials, account.id).save(_profile(name: '乙')),
    ]);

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
    await accounts.removeAccount(account.id);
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
    await accounts.removeAccount(account.id);
    account = (await accounts.retain(
      'fixture-a',
      retainSession: true,
    )).account!;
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
    final unprobed = SecureMaterialStore(transport: transport);
    final blocked = AiProfileStore(unprobed, account.id);
    await expectLater(blocked.load(), unavailable);
    await expectLater(blocked.save(_profile()), unavailable);
    expect(await store.load(), isEmpty);
  });

  test('普通登出保留模型设置，清除账号数据时删除设置和密钥', () async {
    final key = 'ai-profiles.v1.${account.id}';
    await materials.write(key, 'fixture-a');
    await accounts.signOut();
    expect(await materials.read(key), 'fixture-a');
    transport.deleted.clear();
    await accounts.removeAccount(account.id);
    expect(
      transport.deleted.where((name) => name.endsWith('.${account.id}')),
      unorderedEquals([
        'ubaa.material.v2.$key',
        'ubaa.material.v2.ai-enabled.v1.${account.id}',
        'ubaa.material.v2.mail-credential.v1.${account.id}',
        'ubaa.material.v2.sync-rvk.v1.${account.id}',
        'ubaa.material.v2.cache-key.${account.id}',
      ]),
    );
    expect(await materials.read(key), isNull);
    expect((await accounts.read())!.account, isNull);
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
      MaterialTransactionRecovery.reconciled,
    );
    expect(await materials.read(key), isNull);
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
