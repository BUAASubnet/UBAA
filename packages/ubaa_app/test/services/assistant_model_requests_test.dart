import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

import 'assistant_agenda_fakes.dart';

void main() {
  late AccountAssistant service;
  late AiProfileStore store;
  late AiModelProfile selected;
  late FakeAssistantTurn turn;
  late Completer<void> sent;
  late Completer<List<String>> models;
  late int calls;
  late String supplied;
  late Dialect sentDialect;
  setUp(() async {
    final accounts = await savedAccounts() as LocalAccountStateStore;
    store = AiProfileStore.fromSnapshot(accounts, (await accounts.capture())!);
    turn = FakeAssistantTurn();
    sent = Completer();
    models = Completer();
    calls = 0;
    service = AccountAssistant(
      store,
      configDir: '/fixture',
      open:
          ({
            required binding,
            required baseUrl,
            required model,
            required apiKey,
            required options,
          }) async {
            expect(options.nonStreaming, isFalse);
            return turn;
          },
      models:
          ({
            required binding,
            required baseUrl,
            required apiKey,
            required options,
            required cancellation,
          }) {
            calls++;
            supplied = apiKey;
            sentDialect = options.dialect;
            sent.complete();
            return models.future;
          },
    );
    addTearDown(service.dispose);
    await service.save(
      const AiModelProfile(
        consentConfirmed: true,
        id: '',
        name: '服务',
        baseUrl: 'https://one.example.org',
        model: 'demo',
        dialect: AiDialect.openAi,
      ),
      'fixture-secret',
    );
    selected = (await service.profiles()).single;
  });
  test('旧配置未选模型可主动列出，同址沿用原密钥和方言，不打开聊天', () async {
    await service.save(selected.copyWith(consentConfirmed: false), null);
    final legacy = (await service.profiles()).single;
    expect(legacy.consentConfirmed, isFalse);
    final list = service.listModels(legacy.copyWith(model: ''), null);
    await sent.future;
    expect(supplied, 'fixture-secret');
    expect(sentDialect, Dialect.openAi);
    models.complete(['example']);
    expect(await list, ['example']);
    expect(turn.probes, 0);
  });
  test('换接收方时拒绝复用旧密钥，取消前未发出的列表不请求', () async {
    final moved = selected.copyWith(baseUrl: 'https://two.example.org');
    for (final key in [null, 'fixture-secret']) {
      await expectLater(
        service.listModels(moved, key),
        throwsA(isA<AiException>()),
      );
    }
    final token = AiRequestCancellation()..cancel();
    await expectLater(
      service.listModels(selected, null, cancellation: token),
      throwsA(isA<AiException>()),
    );
    expect(calls, 0);
  });
  test('显式非流式与结构化能力独立于诊断，探测成功后当前连接自动保存', () async {
    final pending = service.test(selected, null);
    await turn.started.future;
    turn.capability.complete(
      const BridgeAiCapabilities(
        protocol: ProtocolFamily.openAiChat,
        vision: Support.unknown,
        reasoning: Support.unknown,
        streaming: Support.unknown,
        tools: Support.supported,
        nonStreaming: true,
      ),
    );
    final result = await pending;
    expect(result.streamIssue, isNull);
    expect(result.nonStreaming, isTrue);
    expect((await service.profiles()).single.probe, result.record);
  });
  test('探测中取消会中止原句柄，不发布或保存迟到结果', () async {
    final token = AiRequestCancellation();
    final pending = service.test(selected, null, cancellation: token);
    await turn.started.future;
    token.cancel();
    await expectLater(pending, throwsA(isA<AiException>()));
    expect(turn.cancelled, isTrue);
    expect(turn.released, isTrue);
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
    expect((await service.profiles()).single.probe, isNull);
  });
  test('列表返回前改动同账号连接，拒绝交付旧模型', () async {
    final pending = service.listModels(selected, null);
    await sent.future;
    await store.save(
      AiProfile(
        consentConfirmed: true,
        id: selected.id,
        name: selected.name,
        model: 'changed',
        baseUrl: selected.baseUrl,
        apiKey: 'replacement',
      ),
    );
    models.complete(['old']);
    await expectLater(pending, throwsA(isA<AiException>()));
  });
  test('取消列表请求无须等待网络，迟到错误不会交付', () async {
    final token = AiRequestCancellation();
    final pending = service.listModels(selected, null, cancellation: token);
    await sent.future;
    token.cancel();
    await expectLater(pending, throwsA(isA<AiException>()));
    models.completeError(StateError('模拟迟到响应'));
  });
  test('只按分类交付诊断，不显示提供方响应', () async {
    final pending = service.listModels(selected, null);
    await sent.future;
    models.completeError(
      const BridgeAiProviderError(
        issue: ProviderIssue.transport,
        status: 503,
        message: '不公开的错误内容',
      ),
    );
    await expectLater(
      pending,
      throwsA(
        isA<AiException>()
            .having(
              (e) => e.message,
              '诊断',
              allOf(contains('网络'), isNot(contains('不公开'))),
            )
            .having((e) => e.httpStatus, '状态码', 503),
      ),
    );
  });
}
