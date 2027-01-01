import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/shared_accounts.dart';
import 'package:ubaa_app/platform.dart' show DiagnosticHistory;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('准备阶段恢复失败保留原始原因与恢复错误，未进入写入', () async {
    final fakeClient = _ParityClient()
      ..failFirstSigninPrepareWithIbuaa = true
      ..failReauth = true;
    final accounts = _MemoryAccountStore(
      const LocalAccount(
        id: '0123456789abcdef0123456789abcdef',
        username: '20250001',
      ),
    );
    final vault = MemoryCredentialVault();
    await vault.save(
      const Credential(
        username: '20250001',
        password: 'synthetic-password',
        autoLogin: true,
      ),
    );
    final session = AppSession(
      configDir: 'test-config',
      bridge: _ParityBridgeAdapter(fakeClient),
      localAccountStore: accounts,
      credentialVault: vault,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: false);
    await expectLater(
      session.prepareSigninScan(),
      throwsA(isA<BackendException>()),
    );
    final records = session.diagnostics.records;
    expect(records, hasLength(2));
    expect(records.last.relatedIssueId, records.first.issueId);
    expect(records.last.code, UbaaErrorCode.timeout);
    expect(records.first.diagnostic?.reason, 'native_session_unavailable');
    expect(session.diagnostics.recent, hasLength(1));
    expect(fakeClient.prepareSigninCalls, 1);
    expect(fakeClient.reauthIbuaaCalls, 1);
  });
}

final class _ParityBridgeAdapter implements BridgeAdapter {
  _ParityBridgeAdapter(this._client);
  final BridgeSessionClient _client;

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    dynamic appService,
  }) async => _client;

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    dynamic appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) => (
    client: _client,
    snapshot: const BootstrapData(
      todaySchedule: ReadResult<BridgeTodaySchedule>(
        data: BridgeTodaySchedule(classes: <TodayClass>[], date: '2026-09-21'),
      ),
      homeTodos: [],
      mutationSeq: 0,
      accountEpoch: 1,
    ),
  );
}

final class _ParityClient implements BridgeSessionClient {
  final FakeBridgeSessionClient _inner = FakeBridgeSessionClient(
    accountId: '0123456789abcdef0123456789abcdef',
  );

  String? boundIbuaaAccount;
  final List<CoreSlotId> localCoreReads = <CoreSlotId>[];
  final List<CoreSlotId> coreFetches = <CoreSlotId>[];
  final List<DynamicResourceKey> localDynamicReads = <DynamicResourceKey>[];
  bool failFirstSigninPrepareWithIbuaa = false;
  int prepareSigninCalls = 0;
  bool failReauth = false;
  int reauthIbuaaCalls = 0;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _inner.subscribeEvents();

  @override
  CloudSyncBackend? get cloudSyncBackend => null;

  @override
  void declineL0bCredentialTransient(String requestId) =>
      _inner.declineL0bCredentialTransient(requestId);

  @override
  void prepareManualRetry() => _inner.prepareManualRetry();

  @override
  Future<void> dispose() => _inner.dispose();

  @override
  Future<AccountScope> accountScope() => _inner.accountScope();

  @override
  AgendaBackend? get agendaBackend => _inner.agendaBackend;

  @override
  MailService? get mail => _inner.mail;

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => _inner.projectHomeTodos(request: request);

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {
    boundIbuaaAccount = accountId;
  }

  @override
  Future<Object?> readLocalCoreSlot(CoreSlotId id, {String? scopeKey}) async {
    localCoreReads.add(id);
    if (id == CoreSlotId.exams) {
      return const ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: <Exam>[Exam(courseName: '高等数学')],
          notArranged: <Exam>[],
        ),
      );
    }
    return _inner.readLocalCoreSlot(id, scopeKey: scopeKey);
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) async {
    coreFetches.add(id);
    if (id == CoreSlotId.exams) {
      return const ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: <Exam>[Exam(courseName: '高等数学')],
          notArranged: <Exam>[],
        ),
      );
    }
    return _inner.fetchCoreSlot(
      id,
      scopeKey: scopeKey,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    );
  }

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) async {
    localDynamicReads.add(key);
    if (key is ExamArrangementKey) {
      return const ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: <Exam>[Exam(courseName: '数据结构')],
          notArranged: <Exam>[],
        ),
      );
    }
    return null;
  }

  @override
  Future<Object?> fetchDynamicSlot(
    DynamicResourceKey key, {
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) => _inner.fetchDynamicSlot(
    key,
    forceRefresh: forceRefresh,
    cancellation: cancellation,
  );

  @override
  Future<void> reauthenticateIbuaa(String username, String password) async {
    reauthIbuaaCalls++;
    if (failReauth) throw const BackendException(UbaaErrorCode.timeout);
  }

  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    prepareSigninCalls++;
    if (failFirstSigninPrepareWithIbuaa && prepareSigninCalls == 1) {
      throw BackendException(
        UbaaErrorCode.authenticationRequired,
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/auth/ibuaa/mod.rs:152","stage":"ibuaa_native","reason":"native_session_unavailable"}',
        ),
      );
    }
    return _inner.prepareSigninScan();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _MemoryAccountStore implements LocalAccountStore {
  _MemoryAccountStore(this._account);
  final LocalAccount _account;

  @override
  Future<LocalAccountState?> read() async =>
      LocalAccountState(account: _account, canRestore: true, generation: 1);

  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) async => LocalAccountState(
    account: _account,
    canRestore: retainSession,
    generation: 1,
  );

  @override
  Future<Uint8List> cacheKey(LocalAccount account) async =>
      Uint8List.fromList(List<int>.filled(32, 7));

  @override
  Future<void> signOut() async {}

  @override
  Future<void> removeAccount(String accountId) async {}
}
