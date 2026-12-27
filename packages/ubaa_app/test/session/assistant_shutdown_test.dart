import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../services/assistant_agenda_fakes.dart';
import '../services/assistant_storage_fakes.dart';

void main() {
  test('等待模型时关闭：旧工具、对话和视觉不再发请求，普通校园读取仍可用', () async {
    final requests = <String>[];
    final accounts = await savedAccounts() as LocalAccountStateStore;
    final snapshot = (await accounts.capture())!;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, force, cancellation) async {
        requests.add('/campus');
        return <LibraryLoan>[];
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final turn = FakeAssistantTurn();
    final scope = AuthenticatedSession(
      accountKey: 'fixture',
      offline: ValueNotifier(false),
      account: snapshot.state.account!,
      client: client,
      store: store,
      sharedSnapshot: snapshot,
      accounts: accounts,
      createAssistant: (profiles) => AccountAssistant(
        profiles,
        resources: store,
        configDir: '/fixture',
        openHistory: ({required configDir, required accountId}) async =>
            FakeAiHistory(),
        openMemories: ({required history}) async => FakeAiMemories(),
        openAgent: (config, history, handles) async {
          requests.add('/model');
          return turn;
        },
        open:
            ({
              required baseUrl,
              required model,
              required apiKey,
              required options,
              required binding,
            }) async {
              requests.add('/model');
              return turn;
            },
      ),
    );
    addTearDown(scope.dispose);
    await scope.setAssistantEnabled(true);
    final service = scope.assistant!;
    await service.save(
      const AiModelProfile(
        consentConfirmed: true,
        id: '',
        name: '合成服务',
        baseUrl: 'https://example.invalid',
        model: 'fixture',
      ),
      'fixture-key',
    );
    final selected = (await service.profiles()).single;
    final response = service
        .chat(
          '我还借了哪些书',
          conversationId: '对话',
          expectedProfile: selected,
          tools: AiTurnTools(
            onTask: (_) => fail('关闭后不得再交付'),
            onCard: (_) => fail('关闭后不应再交付资料'),
          ),
        )
        .toList();
    await turn.started.future;
    expect(requests, ['/model']);
    final closing = scope.setAssistantEnabled(false);
    expect(turn.cancelled, isTrue);
    await closing;
    expect(await response, isEmpty);
    expect(turn.released, isTrue);
    expect(store.diagnostics.records, isEmpty);
    expect(
      await service
          .chat(
            '新请求',
            conversationId: '对话',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .toList(),
      isEmpty,
    );
    final stopped = throwsA(isA<AiException>());
    await expectLater(service.memories.read(), stopped);
    expect(requests, ['/model']);
    await client.fetchDynamicSlot(const LibraryLoansKey(), forceRefresh: true);
    expect(requests, ['/model', '/campus']);
  });
}
