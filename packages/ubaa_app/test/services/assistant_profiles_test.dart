import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import 'assistant_agenda_fakes.dart';

const _draft = AiModelProfile(
  consentConfirmed: true,
  id: '',
  name: '合成服务',
  baseUrl: 'https://example.invalid/v1',
  model: 'demo',
);
const _probe = (
  vision: AiSupport.unknown,
  reasoning: AiSupport.unknown,
  streaming: AiSupport.unknown,
  tools: AiSupport.supported,
  nonStreaming: true,
);

void main() {
  late AiProfileStore store;
  late AccountAssistant service;
  late LocalAccountStore materials;
  late String slot;
  late FakeAssistantTurn turn;
  late List<String> keys;
  setUp(() async {
    final accounts = await savedAccounts();
    store = accounts.profiles;
    materials = accounts;
    slot = 'ai_profiles';
    turn = FakeAssistantTurn();
    keys = [];
    service = AccountAssistant(
      store,
      configDir: '/fixture',
      open:
          ({
            required binding,
            required baseUrl,
            required apiKey,
            required options,
            required model,
          }) async {
            keys.add(apiKey);
            return turn;
          },
    );
    addTearDown(service.dispose);
  });
  Future<AiModelProfile> current() async => (await service.profiles()).first;

  test('搜索降级只影响当前连接的搜索能力，不改变任务身份', () async {
    await service.save(
      _draft.copyWith(protocol: AiProtocol.anthropic),
      'fixture-a',
    );
    final before = await current();
    expect(before.supportsWebSearch, isTrue);
    await store.recordWebSearchDisabled((await store.load()).single);
    final disabled = await current();
    expect(disabled.matchesTask(before), isTrue);
    expect(disabled.supportsWebSearch, isFalse);
    expect(disabled.copyWith(name: '别名').supportsWebSearch, isFalse);
    for (final next in [
      disabled.copyWith(model: 'other'),
      disabled.copyWith(baseUrl: 'https://other.invalid'),
      disabled.copyWith(protocol: AiProtocol.openAiResponses),
      disabled.copyWith(dialect: AiDialect.openRouter),
      disabled.copyWith(webSearchDisabled: false),
    ]) {
      expect(next.supportsWebSearch, isTrue);
    }
  });

  test('原地址和模型切换协议后清空探测，旧探测不能回写', () async {
    await service.save(_draft.copyWith(probe: _probe), 'fixture-a');
    final before = await current();
    final original = (await store.load()).single;
    final next = before.copyWith(protocol: AiProtocol.openAiResponses);
    expect(next.probe, isNull);
    expect(next.matchesTask(before), isFalse);
    await service.save(next, null);
    await store.recordProbe(original, _probe);
    final after = await current();
    expect(after.protocol, AiProtocol.openAiResponses);
    expect(after.probe, isNull);
    expect(after.matchesTask(before), isFalse);
  });

  test('旧服务测试连接不代为授权，确认升级保留密钥与探测结果', () async {
    await service.save(_draft.copyWith(consentConfirmed: false), 'fixture-a');
    final legacy = await current();
    expect(legacy.consentConfirmed, isFalse);
    final pending = service.test(legacy, null);
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.supported,
        tools: Support.supported,
        nonStreaming: false,
      ),
    );
    await pending;
    final tested = await current();
    expect(tested.consentConfirmed, isFalse);
    await service.save(tested.copyWith(consentConfirmed: true), null);
    final selected = await current();
    expect(selected.consentConfirmed, isTrue);
    expect(selected.probe?.tools, AiSupport.supported);
    expect((await store.load()).single.apiKey, 'fixture-a');
  });

  test('换路径必须换凭据并清空探测，本机地址不会继承远端密钥', () async {
    await service.save(_draft.copyWith(probe: _probe), 'fixture-a');
    final saved = await current();
    final changed = saved.copyWith(baseUrl: 'https://example.invalid/v2');
    expect(changed.requiresConfirmation(saved), isTrue);
    for (final key in [null, ' fixture-a ']) {
      await expectLater(
        service.save(changed, key),
        throwsA(isA<AiException>()),
      );
      await expectLater(
        service.test(changed, key),
        throwsA(isA<AiException>()),
      );
    }
    final local = AiModelProfile(
      consentConfirmed: true,
      id: saved.id,
      name: saved.name,
      model: saved.model,
      probe: saved.probe,
      baseUrl: 'http://127.0.0.1:11434',
      dialect: AiDialect.ollama,
    );
    await expectLater(
      service.test(local, 'fixture-a'),
      throwsA(isA<AiException>()),
    );
    expect(keys, isEmpty);
    await service.save(local, null);
    final actual = await current();
    expect(actual.id, isNot(saved.id));
    expect(actual.probe, isNull);
    expect((await store.load()).single.apiKey, isEmpty);
    await expectLater(
      service.test(local, 'fixture-a'),
      throwsA(isA<AiException>()),
    );
    final probing = service.test(actual, null);
    await turn.started.future;
    expect(keys, ['']);
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.unknown,
        tools: Support.supported,
        nonStreaming: true,
        streamFailure: ProviderIssue.invalidResponse,
      ),
    );
    await probing;
    expect((await current()).probe, _probe);
  });

  test('探测记录不保存诊断正文，单段文本不推断普通模式，换密钥或方言后失效', () async {
    await service.save(_draft, 'fixture-a');
    final selected = await current();
    final probing = service.test(selected, null);
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.unknown,
        tools: Support.unsupported,
        nonStreaming: false,
        toolFailure: ProviderIssue.rateLimited,
      ),
    );
    final report = await probing;
    final probed = await current();
    expect(probed.probe!.nonStreaming, isFalse);
    expect(
      jsonEncode(
        await materials.readValue(slot, domain: ValueDomain.localOnly),
      ),
      isNot(contains(report.toolIssue!)),
    );
    await service.save(probed.copyWith(dialect: AiDialect.moonshot), null);
    expect((await current()).probe, isNull);
    await service.save((await current()).copyWith(probe: _probe), null);
    expect((await current()).probe, _probe);
    await service.save(await current(), 'fixture-b');
    expect((await current()).probe, isNull);
  });

  test('思考强度随配置持久化，修改不清空探测与授权，且会触发会话刷新', () async {
    await service.save(
      _draft.copyWith(probe: _probe, reasoningEffort: AiReasoningEffort.high),
      'fixture-a',
    );
    final saved = await current();
    expect(saved.reasoningEffort, AiReasoningEffort.high);
    expect(saved.probe, _probe);

    final updated = saved.copyWith(reasoningEffort: AiReasoningEffort.low);
    expect(updated.requiresConfirmation(saved), isFalse);
    expect(saved.matchesTask(updated), isFalse);
    await service.save(updated, null);
    final reloaded = await current();
    expect(reloaded.id, saved.id);
    expect(reloaded.reasoningEffort, AiReasoningEffort.low);
    expect(reloaded.probe, _probe);
  });

  test('探测回写不覆盖另一实例的授权，也不写入已轮换密钥的连接', () async {
    await service.save(_draft.copyWith(consentConfirmed: false), 'fixture-a');
    final saved = (await store.load()).single;
    final pending = service.test(await current(), null);
    await turn.started.future;
    await store.save(
      AiProfile(
        consentConfirmed: true,
        id: saved.id,
        name: '改名',
        model: saved.model,
        baseUrl: saved.baseUrl,
        apiKey: '',
      ),
    );
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.supported,
        tools: Support.supported,
        nonStreaming: false,
      ),
    );
    await pending;
    final updated = await current();
    expect(updated.name, '改名');
    expect(updated.consentConfirmed, isTrue);
    expect(updated.probe!.streaming, AiSupport.supported);
    await service.save(updated, 'fixture-b');
    await store.recordProbe(saved, _probe);
    expect((await current()).probe, isNull);
  });

  test('新档未保存时探测不写配置，明确保存只持久化能力和统一授权', () async {
    final pending = service.test(_draft, 'fixture-a');
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.supported,
        tools: Support.supported,
        nonStreaming: false,
      ),
    );
    final result = await pending;
    expect(await service.profiles(), isEmpty);
    final draft = _draft.copyWith(probe: result.record);
    await service.save(draft, 'fixture-a');
    final selected = await current();
    expect(selected.probe, result.record);
    expect(selected.consentConfirmed, isTrue);
  });

  test('单条损坏或标识冲突仅隔离问题条目，选择和修改有效配置不覆盖原件', () async {
    final valid = {
      'name': '服务',
      'baseUrl': _draft.baseUrl,
      'model': 'demo',
      'apiKey': 'fixture-a',
    };
    final bad = [
      {'id': 'bad', 'apiKey': 'fixture-b'},
      {...valid, 'id': 'duplicate'},
      {...valid, 'id': 'duplicate', 'baseUrl': 'https://other.invalid'},
    ];
    await materials.secrets.importLegacy({
      'ai-profiles': jsonEncode([
        ...bad,
        {...valid, 'id': 'a'},
        {...valid, 'id': 'b'},
      ]),
    });
    expect((await service.profiles()).map((p) => p.id), ['a', 'b']);
    await service.select('b');
    await service.save((await current()).copyWith(name: '改名'), null);
    expect((await current()).name, '改名');
    expect(
      (await materials.readValue(slot, domain: ValueDomain.localOnly) as List)
          .skip(2),
      [for (final row in bad) Map.of(row)..remove('apiKey')],
    );
    await store.clear();
    expect(await store.load(), isEmpty);
  });
}
