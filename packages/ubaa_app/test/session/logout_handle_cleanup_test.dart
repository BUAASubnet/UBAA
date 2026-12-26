import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/src/bridge/agenda/live_agenda_backend.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/session/account_lifecycle.dart';
import 'package:ubaa_app/ubaa_app.dart' hide SecureMaterialStore;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../services/assistant_agenda_fakes.dart';
import '../services/assistant_storage_fakes.dart';

void main() {
  group('MUST-FIX 1: LiveAgendaBackend 撤销代次后通过未绑定句柄安全失活', () {
    test('已绑定客户端代次被撤销后，deactivateAndClose 经未绑定句柄成功失活并释放全部句柄', () async {
      final client = _FakeBridgeClient();
      final unscoped = _FakeAgendaStore(fenced: false);
      late _FakeAgendaStore fenced;
      unscoped.onBind = (boundClient) {
        expect(boundClient, same(client));
        return fenced = _FakeAgendaStore(
          fenced: true,
          isFenceRevoked: () => client.revoked,
        );
      };

      final backend = LiveAgendaBackend(
        configDir: '/fixture',
        client: () => client,
        boundClient: () => client,
        openAgendaStore: ({required configDir, required accountId}) async {
          expect(configDir, '/fixture');
          expect(accountId, 'account-1');
          return unscoped;
        },
      );

      await backend.openAccount('account-1');
      expect(backend.openStore, same(fenced));
      expect(backend.openAccountId, 'account-1');
      expect(fenced.activateCalls, 1);
      expect(unscoped.activateCalls, 0);
      expect(unscoped.disposed, isFalse);
      expect(fenced.disposed, isFalse);

      // 模拟 AccountLifecycle.logoutAccount 先撤销代次栅栏。
      client.revoked = true;
      await expectLater(
        backend.syncEnabled(),
        throwsA(
          isA<AgendaException>().having(
            (e) => e.failure,
            'failure',
            AgendaFailure.superseded,
          ),
        ),
      );

      final deactivated = await backend.deactivateAndClose(
        expectedAccountId: 'account-1',
      );
      expect(deactivated, isTrue);
      expect(unscoped.deactivateCalls, 1);
      expect(fenced.deactivateCalls, 0);
      expect(unscoped.disposed, isTrue);
      expect(fenced.disposed, isTrue);
      expect(backend.openStore, isNull);
      expect(backend.openAccountId, isNull);
    });

    test('bindClient 重绑或后绑均保持未绑定句柄存活，直到关闭才一并释放', () async {
      final client1 = _FakeBridgeClient();
      final client2 = _FakeBridgeClient();
      final unscoped = _FakeAgendaStore(fenced: false);
      final boundStores = <_FakeAgendaStore>[];
      unscoped.onBind = (boundClient) {
        final store = _FakeAgendaStore(
          fenced: true,
          isFenceRevoked: () => (boundClient as _FakeBridgeClient).revoked,
        );
        boundStores.add(store);
        return store;
      };

      final backend = LiveAgendaBackend(
        configDir: '/fixture',
        client: () => client2,
        boundClient: () => null,
        openAgendaStore: ({required configDir, required accountId}) async =>
            unscoped,
      );

      await backend.openAccount('account-2');
      expect(backend.openStore, same(unscoped));
      expect(unscoped.disposed, isFalse);

      backend.bindClient(client1);
      expect(boundStores, hasLength(1));
      expect(backend.openStore, same(boundStores[0]));
      expect(unscoped.disposed, isFalse);
      expect(boundStores[0].disposed, isFalse);

      backend.bindClient(client2);
      expect(boundStores, hasLength(2));
      expect(backend.openStore, same(boundStores[1]));
      expect(boundStores[0].disposed, isTrue);
      expect(boundStores[1].disposed, isFalse);
      expect(unscoped.disposed, isFalse);

      client2.revoked = true;
      expect(
        await backend.deactivateAndClose(expectedAccountId: 'account-2'),
        isTrue,
      );
      expect(unscoped.deactivateCalls, 1);
      expect(boundStores[1].deactivateCalls, 0);
      expect(boundStores[1].disposed, isTrue);
      expect(unscoped.disposed, isTrue);
    });

    test(
      'AccountLifecycle.logoutAccount 在 revokeBinding 之后调用 deactivateAndClose 不报 Superseded 且不触发回退双开',
      () async {
        final dir = await Directory.systemTemp.createTemp(
          'ubaa_agenda_revoke_logout_',
        );
        addTearDown(() => dir.delete(recursive: true));

        final materials = SecureMaterialStore(
          transport: MemoryMaterials(),
          configDirectory: dir.path,
        );
        await materials.probe();
        final accounts = LocalAccountStateStore(materials);
        final account = (await accounts.retain(
          'fixture-agenda',
          retainSession: true,
        )).account!;
        final snapshot = (await accounts.capture())!;

        // 放一个真实存在的 agenda SQLite 文件；若 deactivateAgenda 失败，回退路径会调原生 BridgeAgendaStore.open。
        await File(
          '${dir.path}/agenda/${account.id}.sqlite',
        ).create(recursive: true);

        final client = _FakeBridgeClient();
        final events = <String>[];
        materials.revokeAuthorization = () async {
          client.revoked = true;
          events.add('fence.revoked');
        };

        final unscoped = _FakeAgendaStore(
          fenced: false,
          onDeactivate: () => events.add('unscoped.deactivate'),
        );
        late _FakeAgendaStore fenced;
        unscoped.onBind = (_) => fenced = _FakeAgendaStore(
          fenced: true,
          isFenceRevoked: () => client.revoked,
        );

        final backend = LiveAgendaBackend(
          configDir: dir.path,
          client: () => client,
          boundClient: () => client,
          openAgendaStore: ({required configDir, required accountId}) async =>
              unscoped,
        );
        await backend.openAccount(account.id);

        final lifecycle = AccountLifecycle(
          directory: dir.path,
          store: accounts,
          vault: null,
          useNativeAgenda: true,
        );

        await lifecycle.logoutAccount(
          account: account,
          snapshot: snapshot,
          clearAccount: false,
          deactivateAgenda: () =>
              backend.deactivateAndClose(expectedAccountId: account.id),
          logout: (_) async => events.add('client.logout'),
        );

        expect(events, [
          'fence.revoked',
          'unscoped.deactivate',
          'client.logout',
        ]);
        expect(unscoped.deactivateCalls, 1);
        expect(fenced.deactivateCalls, 0);
        expect(unscoped.disposed, isTrue);
        expect(fenced.disposed, isTrue);
      },
    );
  });

  group('MUST-FIX 2: logout(clearAccount: true) 等待 AI SQLite 句柄异步关闭后再删库', () {
    test('等待在途 openHistory 完成并释放句柄后再删除 SQLite 文件', () async {
      final dir = await Directory.systemTemp.createTemp(
        'ubaa_logout_open_history_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final materials = SecureMaterialStore(
        transport: MemoryMaterials(),
        configDirectory: dir.path,
      );
      await materials.probe();
      final accounts = LocalAccountStateStore(materials);
      final account = (await accounts.retain(
        'fixture-ai-open',
        retainSession: true,
      )).account!;

      final aiFile = await File(
        '${dir.path}/ai/${account.id}.sqlite',
      ).create(recursive: true);
      final agendaFile = await File(
        '${dir.path}/agenda/${account.id}.sqlite',
      ).create(recursive: true);

      final client = FakeBridgeSessionClient(accountId: account.id);
      final openStarted = Completer<void>();
      final openRelease = Completer<BridgeAiHistory>();
      bool? aiExistedAtDispose;
      bool? agendaExistedAtDispose;
      final history = _TracingAiHistory(
        onDispose: () {
          aiExistedAtDispose = aiFile.existsSync();
          agendaExistedAtDispose = agendaFile.existsSync();
        },
      );

      final session = AppSession(
        configDir: dir.path,
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: accounts,
        createAssistant: (profiles, resources, business, campus) =>
            AccountAssistant(
              profiles,
              configDir: dir.path,
              resources: resources,
              business: business,
              campus: campus,
              openHistory: ({required configDir, required accountId}) {
                if (!openStarted.isCompleted) openStarted.complete();
                return openRelease.future;
              },
              openMemories: ({required history}) async => FakeAiMemories(),
            ),
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      await session.setAssistantEnabled(true);
      final assistant = session.assistant!;

      final pendingRead = assistant.conversations();
      await openStarted.future;

      var logoutCompleted = false;
      final loggingOut = session.logout(clearAccount: true).whenComplete(() {
        logoutCompleted = true;
      });
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      // client.logout 已完成，正阻塞在 beforeClear 等待在途 openHistory 释放句柄，此时不得删库。
      expect(client.logoutCalls, 1);
      expect(logoutCompleted, isFalse);
      expect(aiFile.existsSync(), isTrue);
      expect(agendaFile.existsSync(), isTrue);

      openRelease.complete(history);
      await loggingOut;
      await expectLater(pendingRead, throwsA(isA<AiException>()));

      expect(history.released, isTrue);
      expect(aiExistedAtDispose, isTrue);
      expect(agendaExistedAtDispose, isTrue);
      expect(aiFile.existsSync(), isFalse);
      expect(agendaFile.existsSync(), isFalse);
    });

    test('等待活跃对话轮次取消与流收尾（_stopping 与 _settling）释放全部句柄后再删除 SQLite 文件', () async {
      final dir = await Directory.systemTemp.createTemp(
        'ubaa_logout_active_chat_',
      );
      addTearDown(() => dir.delete(recursive: true));

      final materials = SecureMaterialStore(
        transport: MemoryMaterials(),
        configDirectory: dir.path,
      );
      await materials.probe();
      final accounts = LocalAccountStateStore(materials);
      final account = (await accounts.retain(
        'fixture-ai-chat',
        retainSession: true,
      )).account!;

      final aiFile = await File(
        '${dir.path}/ai/${account.id}.sqlite',
      ).create(recursive: true);
      final agendaFile = await File(
        '${dir.path}/agenda/${account.id}.sqlite',
      ).create(recursive: true);

      final client = FakeBridgeSessionClient(accountId: account.id);
      final trace = <String>[];
      final filesExistedAtDispose = <String, bool>{};
      final turn = _DelayedCancelAgentSession(
        onDispose: () {
          trace.add('agent.dispose');
          filesExistedAtDispose['agent'] =
              aiFile.existsSync() && agendaFile.existsSync();
        },
      );
      final history = _TracingAiHistory(
        onPageDispose: () {
          trace.add('turn.dispose');
          filesExistedAtDispose['turn'] =
              aiFile.existsSync() && agendaFile.existsSync();
        },
        onDispose: () {
          trace.add('history.dispose');
          filesExistedAtDispose['history'] =
              aiFile.existsSync() && agendaFile.existsSync();
        },
      );

      final session = AppSession(
        configDir: dir.path,
        bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
        localAccountStore: accounts,
        createAssistant: (profiles, resources, business, campus) =>
            AccountAssistant(
              profiles,
              configDir: dir.path,
              resources: resources,
              business: business,
              campus: campus,
              openHistory: ({required configDir, required accountId}) async =>
                  history,
              openMemories: ({required history}) async => FakeAiMemories(),
              openAgent: (config, saved, handles) async => turn,
            ),
      );
      addTearDown(session.dispose);

      await session.bootstrap(triggerStartupRevalidation: false);
      await session.setAssistantEnabled(true);
      final assistant = session.assistant!;
      await assistant.save(
        const AiModelProfile(
          consentConfirmed: true,
          id: '',
          name: '合成服务',
          baseUrl: 'https://example.invalid',
          model: 'fixture',
        ),
        'fixture-key',
      );
      final selected = (await assistant.profiles()).single;

      final response = assistant
          .chat(
            '帮我查一下今天的课表',
            conversationId: 'conv-1',
            expectedProfile: selected,
            tools: testChatTools(),
          )
          .toList();
      await turn.started.future;

      var logoutCompleted = false;
      final loggingOut = session.logout(clearAccount: true).whenComplete(() {
        logoutCompleted = true;
      });
      await turn.cancelRequested.future;
      await Future<void>.delayed(Duration.zero);

      // 阶段 1：cancelTurn 尚在进行（_stopping 未完成），agent 与 history 均未释放且不得删库。
      expect(logoutCompleted, isFalse);
      expect(turn.released, isFalse);
      expect(history.lastPage.released, isFalse);
      expect(history.released, isFalse);
      expect(aiFile.existsSync(), isTrue);
      expect(agendaFile.existsSync(), isTrue);

      // 阶段 2：放行 cancelTurn，但延迟关闭事件流（模拟原生 StreamSink 异步关闭，_settling 仍未完成）。
      // 此时 drain() 与 client.logout() 均已结束，beforeClear 必须继续等待 turn/history 句柄释放！
      turn.cancelRelease.complete();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      expect(client.logoutCalls, 1);
      expect(turn.released, isTrue);
      expect(history.lastPage.released, isFalse);
      expect(history.released, isFalse);
      expect(logoutCompleted, isFalse);
      expect(aiFile.existsSync(), isTrue);
      expect(agendaFile.existsSync(), isTrue);

      // 阶段 3：关闭事件流完成轮次收尾，随后才允许删除 SQLite 文件。
      await turn.replies.close();
      await loggingOut;
      expect(await response, isEmpty);

      expect(turn.released, isTrue);
      expect(history.lastPage.released, isTrue);
      expect(history.released, isTrue);
      expect(trace, ['agent.dispose', 'turn.dispose', 'history.dispose']);
      expect(filesExistedAtDispose, {
        'agent': true,
        'turn': true,
        'history': true,
      });
      expect(aiFile.existsSync(), isFalse);
      expect(agendaFile.existsSync(), isFalse);
    });
  });
}

final class _FakeBridgeClient extends Fake implements BridgeClient {
  bool revoked = false;
}

final class _FakeAgendaStore extends Fake implements BridgeAgendaStore {
  _FakeAgendaStore({
    required this.fenced,
    this.isFenceRevoked,
    this.onDeactivate,
  });

  final bool fenced;
  final bool Function()? isFenceRevoked;
  final void Function()? onDeactivate;
  BridgeAgendaStore Function(BridgeClient client)? onBind;

  int activateCalls = 0;
  int deactivateCalls = 0;
  bool disposed = false;

  void _checkFence() {
    if (fenced && (isFenceRevoked?.call() ?? false)) {
      throw const BridgeAgendaError(failure: CacheError.superseded);
    }
  }

  @override
  BridgeAgendaStore bindClient({required BridgeClient client}) =>
      onBind!(client);

  @override
  Future<void> activate() async {
    _checkFence();
    activateCalls++;
  }

  @override
  Future<void> deactivate() async {
    _checkFence();
    deactivateCalls++;
    onDeactivate?.call();
  }

  @override
  Future<bool> syncEnabled() async {
    _checkFence();
    return false;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

final class _TracingAiPage extends FakeAiPage {
  _TracingAiPage({this.onDispose});

  final void Function()? onDispose;

  @override
  void dispose() {
    super.dispose();
    onDispose?.call();
  }
}

final class _TracingAiHistory extends FakeAiHistory {
  _TracingAiHistory({this.onDispose, this.onPageDispose});

  final void Function()? onDispose;
  final void Function()? onPageDispose;

  @override
  Future<BridgeAgentHistoryTurn> beginAgent({
    required String account,
    required String id,
    required String service,
  }) {
    receivers.add((id, service));
    return Future.value(lastPage = _TracingAiPage(onDispose: onPageDispose));
  }

  @override
  void dispose() {
    super.dispose();
    onDispose?.call();
  }
}

final class _DelayedCancelAgentSession extends FakeAssistantTurn {
  _DelayedCancelAgentSession({this.onDispose});

  final void Function()? onDispose;
  final cancelRequested = Completer<void>();
  final cancelRelease = Completer<void>();

  @override
  Future<DataScope?> supersedeTurn() async {
    if (!cancelRequested.isCompleted) cancelRequested.complete();
    await cancelRelease.future;
    cancelled = true;
    return null;
  }

  @override
  Future<DataScope?> cancelTurn({required int turnId}) async {
    if (!cancelRequested.isCompleted) cancelRequested.complete();
    await cancelRelease.future;
    cancelled = true;
    return null;
  }

  @override
  void dispose() {
    super.dispose();
    onDispose?.call();
  }
}
