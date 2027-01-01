import 'dart:convert';
import 'package:ubaa_bindings/ubaa_bindings.dart' show ValueDomain;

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
  late _Transport transport;
  late LocalAccountStore accounts;
  late LocalAccount account;
  late AiProfileStore store;
  final unavailable = throwsA(isA<SecureMaterialException>());
  final conflict = throwsA(isA<LocalAccountConflict>());
  setUp(() async {
    transport = _Transport();
    accounts = LocalAccountStore(SecureStorage(transport: transport));
    account = await accounts.activate('fixture-a', 'pw');
    await accounts.attach(account, initialPrefs: {});
    store = accounts.profiles;
  });
  Future<String> rows() async => jsonEncode(
    await accounts.readValue('ai_profiles', domain: ValueDomain.localOnly),
  );
  test('联网搜索降级按连接保存，旧配置默认开启，重复通知不写入', () async {
    await store.save(_profile());
    final original = (await store.load()).single;
    expect(original.webSearchDisabled, isFalse);
    expect(await rows(), isNot(contains('webSearchDisabled')));
    await store.save(_profile(id: original.id, name: '新名称', key: ''));
    await store.save(_profile());
    await store.recordWebSearchDisabled(original);
    final profiles = await AiProfileStore(accounts.secrets).load();
    expect(profiles.map((p) => p.webSearchDisabled), [false, true]);
    expect(profiles.last.name, '新名称');
    expect(jsonDecode(await rows()).last['webSearchDisabled'], isTrue);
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

  test('助手开关与配置随同号登录恢复，旧会话不能访问', () async {
    await store.save(_profile());
    await store.setAssistantEnabled(false);
    await accounts.signOut();
    final next = await accounts.activate('fixture-a', 'pw');
    await accounts.attach(next, initialPrefs: {});
    await expectLater(store.load(), conflict);
    expect(await accounts.profiles.assistantEnabled(), isFalse);
    expect((await accounts.profiles.load()).single.apiKey, 'fixture-secret');
    expect(await rows(), isNot(contains('fixture-secret')));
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
    final profiles = await AiProfileStore(accounts.secrets).load();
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
      AiProfileStore(accounts.secrets).save(_profile(name: '乙')),
    ]);

    expect(
      (await store.load()).map((e) => e.name),
      unorderedEquals(['甲', '乙']),
    );
  });
}

final class _Transport implements SecureStorageTransport {
  final values = <String, String>{};
  @override
  Future<Map<String, String>> readAll() async => Map.of(values);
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
    if (failProfileMutation && key.contains('ai_keys.')) {
      throw StateError('合成写入中断');
    }
  }

  @override
  Future<void> delete(String key) async {
    if (failDelete) throw StateError('合成删除失败');
    deleted.add(key);
    values.remove(key);
    if (failProfileMutation && key.contains('ai_keys.')) {
      throw StateError('合成删除中断');
    }
  }
}
