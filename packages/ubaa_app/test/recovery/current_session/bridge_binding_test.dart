import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/bridge/backend_lifecycle.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/materials.dart';
import 'package:ubaa_test_support/recovery.dart';

import '../../support/bridge/fixtures.dart' show currentBridgeContractVersion;

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));

  for (final retainSession in [false, true]) {
    test('生产 BridgeBackend 绑定传递保留标记=$retainSession', () async {
      final materials = syntheticMaterials(MemoryMaterials());
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: retainSession);
      final binding = await accounts.bindSnapshot(
        (await accounts.capture())!,
        requireRestore: false,
      );
      final client = _Client();
      final backend = BridgeBackend(client);
      addTearDown(backend.dispose);

      api.retainSessions.clear();
      await backend.bindSharedAccount(binding);

      expect(api.retainSessions, [retainSession]);
      expect(client.expectedUsername, 'fixture-user');
    });
  }

  test('共享重绑到期后，显式重建等待工厂时拒绝旧日程重开', () async {
    const limit = Duration(seconds: 10);
    final client = _Client();
    final first = _AgendaBackend(client);
    final next = _AgendaBackend(_Client());
    final binding = AsyncPause();
    final factory = AsyncPause();
    final controller = AppController(
      backend: first,
      localAccountStore: await savedAccounts(),
      backendFactory: () async {
        await factory.pause();
        return next;
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize().timeout(limit);
    final oldAgenda = first.agenda;
    final account = oldAgenda.accountId;
    expect(account, isNotNull);
    expect(await oldAgenda.unsyncedCount().timeout(limit), 5);

    client.bindPause = binding;
    controller.internalNetworkDeadline = DateTime.now().add(
      const Duration(seconds: 2),
    );
    final recovery = controller.recoverSession();
    Future<bool>? rebuilding;
    var bindingReleased = false;
    try {
      await binding.reached.timeout(limit);
      expect(oldAgenda.accountId, isNull);
      await recovery.timeout(limit);
      expect(first.pendingBinding!.isCompleted, isFalse);

      rebuilding = controller.rebuildBackend();
      await factory.reached.timeout(limit);
      binding.release();
      bindingReleased = true;
      await first.pendingBinding!.future.timeout(limit);
      expect(oldAgenda.accountId, isNull);
      await expectLater(
        oldAgenda.unsyncedCount().timeout(limit),
        throwsA(
          isA<AgendaException>().having(
            (error) => error.failure,
            '旧日程访问',
            AgendaFailure.inactive,
          ),
        ),
      );
    } finally {
      if (!bindingReleased) binding.release();
      factory.release();
      await recovery.timeout(limit);
      await rebuilding?.timeout(limit);
    }
    expect(await rebuilding, isTrue);
    expect(controller.agenda, same(next.agenda));
    expect(next.agenda.accountId, account);
    expect(await next.agenda.unsyncedCount().timeout(limit), 5);
  });
}

class _Api implements RustLibApi {
  final retainSessions = <bool>[];

  @override
  Future<BridgeSharedAccount> crateApiSharedAccountBridgeSharedAccountCapture({
    required String directory,
    required BigInt generation,
    required bool retainSession,
  }) async {
    retainSessions.add(retainSession);
    return _NativeSharedAccount();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NativeSharedAccount implements BridgeSharedAccount {
  bool disposed = false;
  @override
  void dispose() => disposed = true;
  @override
  bool get isDisposed => disposed;
}

class _Client implements BridgeClient {
  String? expectedUsername;
  AsyncPause? bindPause;
  @override
  int contractVersion() => currentBridgeContractVersion;

  @override
  Future<void> bindSharedAccount({
    required BridgeSharedAccount scope,
    String? expectedDiagnosticsUsername,
  }) async {
    expectedUsername = expectedDiagnosticsUsername;
    await bindPause?.pause();
  }

  @override
  Future<void> dispose() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AgendaBackend extends FakeRecoveryBackend
    implements
        AgendaProvider,
        BackendLifecycle,
        RequiredSessionBackend,
        SharedAccountBackend {
  _AgendaBackend(this.client);
  final _Client client;
  @override
  final agenda = AgendaService(_AgendaStore());
  late final _lifecycle = BridgeBackendLifecycle(
    BridgeContext(client),
    agenda: () => agenda,
    appService: null,
  );
  Completer<void>? pendingBinding;

  @override
  Future<void> bindSharedAccount(SharedAccountBinding binding) async {
    final completion = pendingBinding = Completer<void>();
    try {
      await _lifecycle.bindSharedAccount(binding, () => client);
    } finally {
      completion.complete();
    }
  }

  @override
  Future<RecoveredRouteSession> recoverRequiredSession(
    FeatureId feature,
  ) async => const RecoveredRouteSession(
    route: ConnectionMode.direct,
    profile: UserSummary(username: 'fixture-user'),
  );

  @override
  Future<RecoveredRouteSession> loginRequiredRoute(
    ConnectionMode route,
    LoginInput input,
  ) => throw StateError('日程重绑测试不登录');

  @override
  Future<void> dispose() => _lifecycle.dispose();
}

class _AgendaStore implements AgendaBackend {
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<int> unsyncedCount() async => 5;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
