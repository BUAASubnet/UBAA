import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/services/assistant_records.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../services/assistant_agenda_fakes.dart';
import '../services/assistant_storage_fakes.dart';

void main() {
  test('等待模型时关闭：旧工具、对话、视觉和同步不再发请求，普通校园读取仍可用', () async {
    final requests = <String>[];
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() async {
      http.close(force: true);
      await server.close(force: true);
    });
    server.listen((request) async {
      requests.add(request.uri.path);
      request.response.statusCode = HttpStatus.noContent;
      await request.response.close();
    });
    Future<void> hit(String path) async {
      final request = await http.get(server.address.address, server.port, path);
      await (await request.close()).drain<void>();
    }

    final accounts = await savedAccounts() as SecureLocalAccountStore;
    final snapshot = (await accounts.capture())!;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, force, cancellation) async {
        await hit('/campus');
        return <LibraryLoan>[];
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final turn = FakeAssistantTurn();
    final scope = AccountSessionScope(
      generation: 1,
      account: snapshot.state.account!,
      client: client,
      store: store,
      sharedSnapshot: snapshot,
      accounts: accounts,
      createAssistant: (profiles) => AccountAssistant(
        profiles,
        configDir: '/fixture',
        records: AssistantRecords(store, client),
        checkInput: ({required text}) => false,
        temporary: FakeAiPage.new,
        open:
            ({
              required baseUrl,
              required model,
              required apiKey,
              required options,
              required binding,
            }) async {
              await hit('/model');
              return turn;
            },
        openSync:
            ({
              required memories,
              required accountId,
              required owner,
              code,
            }) async {
              await hit('/sync');
              fail('关闭后不应打开同步');
            },
      ),
    );
    addTearDown(scope.dispose);
    await scope.setAssistantEnabled(true);
    final service = scope.assistant!;
    await service.save(
      const AiModelProfile(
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
          expectedProfile: selected,
          tools: AiTurnTools(onCard: (_) => fail('关闭后不应再交付资料')),
        )
        .toList();
    await turn.started.future;
    expect(requests, ['/model']);
    final closing = scope.setAssistantEnabled(false);
    expect(turn.cancelled, isTrue);
    await closing;
    expect(await response, isEmpty);
    expect(turn.released, isTrue);
    expect(
      await turn.read!(
        const BridgeRecordQuery(
          topic: BridgeRecordTopic.loans,
          evidence: BridgeRecordSpan(start: 0, end: 7),
        ),
      ),
      BridgeRecordState.cancelled,
    );
    expect(
      await service.chat('新请求', expectedProfile: selected).toList(),
      isEmpty,
    );
    final stopped = throwsA(isA<AiException>());
    await expectLater(
      service.recognizeSlide(Uint8List(0), expectedProfile: selected).toList(),
      stopped,
    );
    await expectLater(service.sync.state(), stopped);
    await expectLater(service.memories.read(), stopped);
    expect(requests, ['/model']);
    await client.fetchDynamicSlot(const LibraryLoansKey(), forceRefresh: true);
    expect(requests, ['/model', '/campus']);
  });
}
