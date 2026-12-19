import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/recovery.dart';

class _Client implements BridgeClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不应重新建立连接');
}

class _History implements BridgeAiHistory {
  bool enabled = false;
  @override
  Future<bool> syncEnabled() async => enabled;
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('不应访问模型服务');
}

class _Memory implements BridgeAiMemories {
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('不应开启记忆或调用模型');
}

class _Sync implements BridgeAiSync {
  _Sync(this.client, this.history, this.store);
  final _Client client;
  final _History history;
  final AiProfileStore store;
  final checked = Completer<void>();
  final result = Completer<String>();
  String? received;
  String? pending;
  int runs = 0;
  @override
  Future<String> verify({required BridgeClient client, required bool recover}) {
    expect(client, same(this.client));
    expect(recover, received != null);
    checked.complete();
    return result.future;
  }

  @override
  Future<void> enable() async {
    expect(await store.syncCode(), 'b' * 64);
    history.enabled = true;
  }

  @override
  Future<BridgeAiSyncReport> run({
    required BridgeClient client,
    required bool clearConfirmed,
  }) async {
    expect(client, same(this.client));
    expect(received, 'b' * 64);
    expect(clearConfirmed, isFalse);
    runs++;
    pending = 'pending';
    throw const BridgeAiSyncError(failure: BridgeAiSyncFailure.outcomeUnknown);
  }

  @override
  Future<String?> pendingId() async => pending;
  @override
  void dispose() {}
  @override
  dynamic noSuchMethod(Invocation invocation) => throw StateError('意外调用');
}

void main() {
  late AccountAssistant assistant;
  late MobileAccountStateStore accounts;
  late AiProfileStore store;
  late _Sync sync;
  late _History history;
  setUp(() async {
    accounts = await savedAccounts() as MobileAccountStateStore;
    final account = (await accounts.read())!.account!;
    store = AiProfileStore(accounts.materials, account.id);
    final client = _Client();
    history = _History();
    sync = _Sync(client, history, store);
    assistant = AccountAssistant(
      store,
      configDir: '/fixture',
      syncClient: (alias) {
        expect(alias, account.id);
        return client;
      },
      openHistory: ({required configDir, required accountId}) async => history,
      openMemories:
          ({required binding, required history, required accountKey}) async =>
              _Memory(),
      openSync:
          ({
            required memories,
            required accountId,
            required owner,
            code,
          }) async {
            expect(accountId, account.id);
            expect(owner, account.username);
            sync.received = code;
            return sync;
          },
    );
    addTearDown(assistant.dispose);
  });
  test('启用先核对云端再存密钥，手动同步结果未知，不自动重发', () async {
    expect((await assistant.sync.state()).enabled, isFalse);
    expect(sync.checked.isCompleted, isFalse);
    final task = assistant.sync.enableConfirmed();
    await sync.checked.future;
    expect(await store.syncCode(), isNull);
    sync.result.complete('b' * 64);
    await task;
    expect(sync.runs, 0);
    expect(await assistant.sync.recoveryCode(), 'b' * 64);
    final changed = assistant.memories.changes.first;
    await expectLater(
      assistant.sync.run(),
      throwsA(
        isA<AiException>().having((e) => e.message, '提示', contains('未知')),
      ),
    );
    await changed.timeout(const Duration(seconds: 2));
    expect((await assistant.sync.state()).pendingId, 'pending');
    expect(sync.runs, 1);
  });
  test('错误恢复码不覆盖本机旧密钥', () async {
    await store.saveVerifiedSyncCode(null, 'c' * 64);
    final task = assistant.sync.enableConfirmed(recoveryCode: 'a' * 64);
    await sync.checked.future;
    sync.result.completeError(
      const BridgeAiSyncError(failure: BridgeAiSyncFailure.invalidKey),
    );
    await expectLater(task, throwsA(isA<AiException>()));
    expect(history.enabled, isFalse);
    expect(await store.syncCode(), 'c' * 64);
  });
  test('核对期间撤销，不发布密钥或启用', () async {
    final task = assistant.sync.enableConfirmed();
    await sync.checked.future;
    await accounts.signOut();
    sync.result.complete('b' * 64);
    await expectLater(task, throwsA(isA<AiException>()));
    expect(history.enabled, isFalse);
    expect(
      await accounts.materials.read(
        MobileAccountStateStore.aiSyncKey(store.accountId),
      ),
      isNull,
    );
  });
}
