import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../../support/rust_library.dart';
import '_bridge_agenda.dart';

AgendaTime get _now =>
    AgendaTime(rfc3339: '2026-11-02T10:00:00+08:00', timezone: 'Asia/Shanghai');

AgendaDraft _draft(String title) => AgendaDraft(
  content: AgendaContent(kind: AgendaKind.task, title: title, allDay: false),
  exdates: [],
);

Future<BridgeSharedAccount> _captureScope(
  SecureLocalAccountStore accounts,
) async {
  final binding = await accounts.bindSnapshot((await accounts.capture())!);
  return BridgeSharedAccount.capture(
    directory: binding.directory,
    generation: BigInt.from(binding.generation),
    retainSession: binding.snapshot.state.canRestore,
  );
}

/// 退出协议由 Rust Mock 验证；此原生用例只验证真实本机库与应用接线。
final class _LocalOnlyAdapter implements BridgeAdapter {
  _LocalOnlyAdapter();

  final BridgeAdapter _inner = const LiveBridgeAdapter();
  final List<_LocalOnlyLogoutClient> clients = <_LocalOnlyLogoutClient>[];

  @override
  Future<BridgeSessionClient> open({
    required String configDir,
    BridgeAppService? appService,
  }) async => _LocalOnlyLogoutClient(
    await _inner.open(configDir: configDir, appService: appService),
  );

  @override
  ({BridgeSessionClient client, BootstrapData snapshot}) openAccount({
    required String configDir,
    BridgeAppService? appService,
    required String accountId,
    required String expectedIdentity,
    required List<int> cacheKey,
  }) {
    final opened = _inner.openAccount(
      configDir: configDir,
      appService: appService,
      accountId: accountId,
      expectedIdentity: expectedIdentity,
      cacheKey: cacheKey,
    );
    final wrapped = _LocalOnlyLogoutClient(opened.client);
    clients.add(wrapped);
    return (client: wrapped, snapshot: opened.snapshot);
  }
}

final class _LocalOnlyLogoutClient implements BridgeSessionClient {
  _LocalOnlyLogoutClient(this._delegate);

  final BridgeSessionClient _delegate;
  int logoutCalls = 0;

  @override
  int get contractVersion => _delegate.contractVersion;

  @override
  ClassroomService? get classroom => _delegate.classroom;

  @override
  SpocFilesService? get spocFiles => _delegate.spocFiles;

  @override
  Stream<AppBridgeEvent> subscribeEvents() => _delegate.subscribeEvents();

  @override
  Future<void> bindSharedAccount(
    BridgeSharedAccount scope, {
    String? expectedUsername,
  }) => _delegate.bindSharedAccount(scope, expectedUsername: expectedUsername);

  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) =>
      _delegate.bindIbuaaTicketKey(accountId: accountId, key: key);

  @override
  Future<void> releaseSharedAccountForLogin() =>
      _delegate.releaseSharedAccountForLogin();

  @override
  Future<void> releaseRevokedSharedAccountForLogin(BridgeSharedAccount scope) =>
      _delegate.releaseRevokedSharedAccountForLogin(scope);

  @override
  Future<void> clearIbuaaTicket() => _delegate.clearIbuaaTicket();

  @override
  Future<void> reauthenticateIbuaa(String username, String password) =>
      _delegate.reauthenticateIbuaa(username, password);

  @override
  Future<Object?> readLocalDynamicSlot(DynamicResourceKey key) =>
      _delegate.readLocalDynamicSlot(key);

  @override
  void endLocalSession() => _delegate.endLocalSession();

  @override
  void clearBusinessSessionCache() => _delegate.clearBusinessSessionCache();

  @override
  Future<String> exportRawDiagnostics() => _delegate.exportRawDiagnostics();

  @override
  Future<AccountScope> accountScope() => _delegate.accountScope();

  @override
  void onNetworkChanged({required bool online}) =>
      _delegate.onNetworkChanged(online: online);

  @override
  Future<void> logout({BridgeSharedAccount? sharedScope}) async {
    logoutCalls++;
  }

  @override
  Future<void> dispose() => _delegate.dispose();

  @override
  IhomeService? get ihome => _delegate.ihome;

  @override
  BhpanService? get bhpan => _delegate.bhpan;

  @override
  CloudPrintService? get cloudPrint => _delegate.cloudPrint;

  @override
  AgendaBackend? get agendaBackend => _delegate.agendaBackend;

  @override
  Future<CacheUsageSummary> cacheUsage() => _delegate.cacheUsage();

  @override
  Future<CacheClearOutcome> clearBusinessCache() =>
      _delegate.clearBusinessCache();

  @override
  Future<List<String>> readJudgeOverrides({required String term}) =>
      _delegate.readJudgeOverrides(term: term);

  @override
  Future<GradeScoreBaseline?> readGradeScoreBaseline({
    required String term,
    StudentKind? degree,
  }) => _delegate.readGradeScoreBaseline(term: term, degree: degree);

  @override
  Future<GradeScoreBaseline?> updateGradeScoreBaseline({
    required GradeScoreBaseline latest,
    GradeScoreBaseline? legacy,
    StudentKind? degree,
  }) => _delegate.updateGradeScoreBaseline(
    latest: latest,
    legacy: legacy,
    degree: degree,
  );

  @override
  Future<CampusAccountSnapshot> readCachedCampusAccount() =>
      _delegate.readCachedCampusAccount();

  @override
  Future<PortalIdentity> fetchPortalIdentity() =>
      _delegate.fetchPortalIdentity();

  @override
  Future<NetworkUsage> fetchNetworkUsage() => _delegate.fetchNetworkUsage();

  @override
  Future<FinanceSnapshot?> readCachedFinance() => _delegate.readCachedFinance();

  @override
  Future<FinanceSnapshot> fetchFinanceIncomes() =>
      _delegate.fetchFinanceIncomes();

  @override
  Future<HealthCloudPage> fetchHealthCloudPage({String? year}) =>
      _delegate.fetchHealthCloudPage(year: year);
  @override
  Future<DormitorySnapshot> fetchDormitorySnapshot() =>
      _delegate.fetchDormitorySnapshot();

  @override
  Future<HomeTodoProjection?> projectHomeTodos({
    required HomeTodoRequest request,
  }) => _delegate.projectHomeTodos(request: request);

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('本机退出用例不得触发其他客户端入口: ${invocation.memberName}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('普通消费者关闭保留另一消费者的真实日程和缓存能力', (tester) async {
    await initializeRustLibrary();
    final root = await Directory.systemTemp.createTemp('ubaa-shared-close-');
    final accounts = await openAccounts(root);
    final retained = await accounts.retain(
      'synthetic-user',
      retainSession: true,
    );
    final key = await accounts.cacheKey(retained.account!);
    final sessionA = AppSession(
      configDir: root.path,
      bridge: _LocalOnlyAdapter(),
      localAccountStore: accounts,
    );
    final sessionB = AppSession(
      configDir: root.path,
      bridge: _LocalOnlyAdapter(),
      localAccountStore: await openAccounts(root),
    );
    final agendaBackend = BridgeAgendaBackend(root.path);
    final agendaB = AgendaService(agendaBackend);
    BridgeSharedAccount? scopeB;
    BridgeClient? cacheClient;
    try {
      await sessionA.bootstrap(triggerStartupRevalidation: false);
      await sessionB.bootstrap(triggerStartupRevalidation: false);
      scopeB = await _captureScope(accounts);
      agendaBackend.bindSharedScope(scopeB);
      await agendaB.openAccount(retained.account!.id);
      await agendaB.unsyncedCount();
      final before = (await accounts.read())!;

      await sessionA.dispose();

      final item = await agendaB.create(_draft('合成关闭后事项'), _now);
      expect((await agendaB.get(item.id))!.content.title, '合成关闭后事项');
      cacheClient = BridgeClient.openAccount(
        configDir: root.path,
        accountId: before.account!.id,
        expectedIdentity: before.account!.username,
        cacheKey: key,
      ).client;
      expect((await cacheClient.cacheUsage()).entryCount, BigInt.zero);
      expect((await accounts.read())!.generation, before.generation);
      expect((await accounts.read())!.canRestore, isTrue);
    } finally {
      key.fillRange(0, key.length, 0);
      await cacheClient?.dispose();
      await agendaB.dispose();
      scopeB?.dispose();
      await agendaBackend.dispose();
      await sessionA.dispose();
      await sessionB.dispose();
      await root.delete(recursive: true);
    }
  });

  testWidgets('显式全局退出后本进程也不能读取或重新打开旧缓存', (tester) async {
    await initializeRustLibrary();
    final root = await Directory.systemTemp.createTemp('ubaa-global-logout-');
    final accounts = await openAccounts(root);
    final retained = await accounts.retain(
      'synthetic-user',
      retainSession: true,
    );
    final adapter = _LocalOnlyAdapter();
    final session = AppSession(
      configDir: root.path,
      bridge: adapter,
      localAccountStore: accounts,
    );
    final key = await accounts.cacheKey(retained.account!);
    try {
      await session.bootstrap(triggerStartupRevalidation: false);
      final client = adapter.clients.single;
      final before = jsonDecode(await client.exportRawDiagnostics()) as Map;
      expect(before['enabled'], isTrue);

      await session.logout();
      expect(client.logoutCalls, 1);
      final after = jsonDecode(await client.exportRawDiagnostics()) as Map;
      expect(after['enabled'], isFalse);
      expect(after['records'], isEmpty);
      expect(() => client.prepareLogin(), throwsStateError);
      expect((await accounts.read())!.canRestore, isFalse);

      final inspector = BridgeClient.openAccount(
        configDir: root.path,
        accountId: retained.account!.id,
        expectedIdentity: retained.account!.username,
        cacheKey: key,
      ).client;
      try {
        expect((await inspector.cacheUsage()).entryCount, BigInt.zero);
      } finally {
        await inspector.dispose();
      }

      final fresh = await accounts.retain(
        'synthetic-user',
        retainSession: true,
      );
      await session.logout();
      expect((await accounts.read())!.generation, fresh.generation);
      expect((await accounts.read())!.canRestore, isTrue);
    } finally {
      key.fillRange(0, key.length, 0);
      await session.dispose();
      await root.delete(recursive: true);
    }
  });

  testWidgets('Core事务已提交但共享身份随后撤销，交付拒绝且真实记录仍存在', (tester) async {
    await initializeRustLibrary();
    final root = await Directory.systemTemp.createTemp('ubaa-shared-delivery-');
    final accounts = await openAccounts(root);
    final state = await accounts.retain('synthetic-user', retainSession: true);
    final binding = await accounts.bindSnapshot((await accounts.capture())!);
    final scope = await BridgeSharedAccount.capture(
      directory: binding.directory,
      generation: BigInt.from(binding.generation),
      retainSession: binding.snapshot.state.canRestore,
    );
    final handle = await BridgeAgendaStore.openShared(
      configDir: root.path,
      accountId: state.account!.id,
      scope: scope,
    );
    BridgeAgendaStore? inspect;
    try {
      final item = await handle.create(
        draft: BridgeAgendaDraft(
          content: const BridgeAgendaContent(
            kind: BridgeAgendaKind.task,
            title: '合成已提交事项',
            allDay: false,
          ),
          exdates: const [],
        ),
        now: const BridgeAgendaTime(
          rfc3339: '2026-11-02T10:00:00+08:00',
          timezone: 'Asia/Shanghai',
        ),
      );
      await (await openAccounts(root)).signOut();
      var delivered = false;
      await expectLater(
        binding.commit(() {
          delivered = true;
        }),
        throwsA(isA<LocalAccountConflict>()),
      );
      expect(delivered, isFalse);
      inspect = await BridgeAgendaStore.open(
        configDir: root.path,
        accountId: state.account!.id,
      );
      expect((await inspect.get_(itemId: item.id))!.content.title, '合成已提交事项');
      expect(await inspect.unsyncedCount(), 1);
    } finally {
      handle.dispose();
      inspect?.dispose();
      scope.dispose();
      await root.delete(recursive: true);
    }
  });

  for (final action in ['退出', '切号', '退出重登', '撤销许可']) {
    testWidgets('外部$action后旧消费者不能提交真实日程事务', (tester) async {
      await initializeRustLibrary();
      final root = await Directory.systemTemp.createTemp('ubaa-shared-revoke-');
      final accounts = await openAccounts(root);
      final retained = await accounts.retain(
        'synthetic-user',
        retainSession: true,
      );
      final scope = await _captureScope(accounts);
      final backend = BridgeAgendaBackend(root.path)..bindSharedScope(scope);
      final agenda = AgendaService(backend);
      try {
        await agenda.openAccount(retained.account!.id);
        await agenda.unsyncedCount();
        final external = await openAccounts(root);
        if (action == '撤销许可') {
          await external.revokeIfCurrent((await external.capture())!);
        } else {
          await external.signOut();
        }
        if (action == '切号') {
          await external.retain('synthetic-other', retainSession: true);
        }
        if (action == '退出重登') {
          await external.retain('synthetic-user', retainSession: true);
        }
        await expectLater(
          agenda.create(_draft('禁止迟到事项'), _now),
          throwsA(isA<AgendaException>()),
        );
      } finally {
        await agenda.dispose();
        scope.dispose();
        await backend.dispose();
        await root.delete(recursive: true);
      }
    });
  }
}
