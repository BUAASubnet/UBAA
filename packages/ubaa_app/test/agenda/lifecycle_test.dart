import 'dart:async';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import '../recovery/backend_rebuild/fakes.dart' as rebuild;

void main() {
  test('手动日程同步的准备和确认拒绝都提示，本机修改触发的自动同步不提示', () async {
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await backend.agenda.unsyncedCount();
    final service = controller.agenda!;
    final now = AgendaTime(
      rfc3339: '2026-11-10T08:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    const denied = BackendException(UbaaErrorCode.updateRequired);
    var prompts = 0;
    final subscription = controller.updatePromptRequests.listen(
      (_) => prompts++,
    );
    addTearDown(subscription.cancel);

    backend.data.rejectPrepare = true;
    expect(
      () => controller.prepareAgendaSync(AgendaSyncAction.createConfirmed, now),
      throwsA(same(denied)),
    );
    await Future<void>.delayed(Duration.zero);
    expect(prompts, 1);
    backend.data.rejectPrepare = false;

    final job = controller.prepareAgendaSync(AgendaSyncAction.pull, now);
    await expectLater(job(), throwsA(same(denied)));
    await Future<void>.delayed(Duration.zero);
    expect(prompts, 2);

    final background = service.syncUpdates
        .skipWhile((state) => !state.running)
        .firstWhere(
          (state) => !state.running && identical(state.error, denied),
        );
    await service.complete('synthetic-local-item', null, true, now);
    await background;
    expect(backend.data.localCompletions, 1);
    expect(backend.data.syncRuns, [
      AgendaSyncAction.pull,
      AgendaSyncAction.push,
    ]);
    expect(prompts, 2);
  });

  test('退出等待旧写入时安全索引先禁止恢复', () async {
    final accounts = _ObservedAccounts(await support.savedAccounts());
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await backend.agenda.unsyncedCount();
    backend.data.writeGate = Completer<void>();
    final writing = expectLater(
      backend.agenda.clearLocalData(),
      throwsA(isA<AgendaException>()),
    );
    await backend.data.writeStarted.future;
    var done = false;
    final signingOut = controller.logout().then((_) => done = true);
    try {
      // 文件锁不保证根事务 FIFO；等待真实退出持久化，日程写入仍保持挂起。
      await accounts.signedOut.future;
      expect((await accounts.read())!.canRestore, isFalse);
      expect(backend.data.rows, 5);
      expect(done, isFalse);
      await expectLater(
        backend.agenda.unsyncedCount(),
        throwsA(isA<AgendaException>()),
      );
    } finally {
      backend.data.writeGate!.complete();
      await writing;
      await signingOut;
    }
    expect(backend.data.rows, 0);
    expect(backend.data.active, isFalse);
  });

  test('后端工厂等待旧日程写入收尾后才建立继任服务', () async {
    final first = _RebuildBackend()..dead = true;
    final next = _RebuildBackend();
    var built = false;
    final controller = AppController(
      backend: first,
      backendFactory: () {
        built = true;
        return next;
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await rebuild.cachedHome(controller, first);
    await first.agenda.unsyncedCount();
    first.data.writeGate = Completer<void>();
    final writing = expectLater(
      first.agenda.clearLocalData(),
      throwsA(isA<AgendaException>()),
    );
    await first.data.writeStarted.future;
    final recovering = controller.resumeSession();
    try {
      await Future<void>(() {});
      expect(first.agenda.accountId, isNull);
      expect(built, isFalse);
      expect(first.data.rows, 5);
    } finally {
      first.data.writeGate!.complete();
      await writing;
      await recovering;
    }
    expect(first.data.rows, 0);
    expect(built, isTrue);
    expect(controller.agenda, same(next.agenda));
    expect(first.data.active, isFalse);
  });

  test('显式重建工厂等待期间先撤销旧日程引用和迟到读取', () async {
    final first = _RebuildBackend();
    final next = _RebuildBackend();
    final factoryStarted = Completer<void>();
    final factoryGate = Completer<UbaaBackend>();
    final controller = AppController(
      backend: first,
      backendFactory: () {
        factoryStarted.complete();
        return factoryGate.future;
      },
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await rebuild.cachedHome(controller, first);
    await first.agenda.unsyncedCount();
    final account = first.agenda.accountId;
    first.data.countStarted = Completer<void>();
    first.data.countGate = Completer<int>();
    final reading = first.agenda.unsyncedCount();
    await first.data.countStarted.future;
    final rebuilding = controller.rebuildBackend();
    try {
      await factoryStarted.future;
      final rejected = expectLater(
        reading,
        throwsA(
          isA<AgendaException>().having(
            (error) => error.failure,
            '旧实例迟到结果',
            AgendaFailure.superseded,
          ),
        ),
      );
      first.data.countGate!.complete(99);
      await rejected;
      expect(first.agenda.accountId, isNull);
    } finally {
      factoryGate.complete(next);
      await rebuilding;
    }
    expect(await rebuilding, isTrue);
    expect(controller.agenda, same(next.agenda));
    expect(next.agenda.accountId, account);
  });

  test('日程停用尚未返回也先持久禁止账号自动恢复', () async {
    final accounts = _MissingKey(await support.savedAccounts());
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await backend.agenda.unsyncedCount();
    backend.data.deactivateGate = Completer<void>();
    var done = false;
    final signingOut = controller.logout().then((_) => done = true);
    await accounts.signedOut.future;
    try {
      expect((await accounts.read())!.canRestore, isFalse);
      expect(done, isFalse);
    } finally {
      backend.data.deactivateGate!.complete();
      await signingOut;
    }
  });

  test('退出等待安全索引时立即撤销旧日程引用和迟到结果', () async {
    final accounts = _SlowSignOut(await support.savedAccounts());
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    backend.data.countGate = Completer<int>();
    final reading = backend.agenda.unsyncedCount();
    await backend.data.countStarted.future;
    final rejected = expectLater(reading, throwsA(isA<AgendaException>()));
    final signingOut = controller.logout();
    await accounts.started.future;
    backend.data.countGate!.complete(99);
    try {
      await rejected;
      await expectLater(
        backend.agenda.unsyncedCount(),
        throwsA(isA<AgendaException>()),
      );
    } finally {
      accounts.gate.complete();
      await signingOut;
    }
  });

  test('核实新账号后等待旧索引关闭时不交付旧日程结果', () async {
    final accounts = _SlowSignOut(await support.savedAccounts(), skipCalls: 1);
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    backend.data.countGate = Completer<int>();
    final reading = backend.agenda.unsyncedCount();
    await backend.data.countStarted.future;
    final rejected = expectLater(reading, throwsA(isA<AgendaException>()));
    backend.username = 'fixture-other';
    controller.setUsername('fixture-other');
    controller.setPassword('synthetic');
    final login = controller.submitLogin(preserveHome: true);
    await accounts.started.future;
    backend.data.countGate!.complete(99);
    try {
      await rejected;
    } finally {
      accounts.gate.complete();
      await login;
    }
    expect(controller.phase, AppPhase.home);
    // 等待新账号日程的真实读取，避免依赖登录收尾与日程打开的微任务次序。
    backend.data.countGate = null;
    expect(await backend.agenda.unsyncedCount(), 5);
    expect(backend.data.accounts, hasLength(2));
    expect(backend.data.accounts.first, isNot(backend.data.accounts.last));
  });
  for (final failed in [false, true]) {
    test('等待重建工厂时撤销日程，工厂${failed ? "失败恢复原服务" : "成功启用继任服务"}', () async {
      final first = _RebuildBackend()..dead = true;
      final next = _RebuildBackend();
      final factoryStarted = Completer<void>();
      final factoryGate = Completer<UbaaBackend>();
      final controller = AppController(
        backend: first,
        backendFactory: () {
          factoryStarted.complete();
          return factoryGate.future;
        },
        localAccountStore: await support.savedAccounts(),
      );
      addTearDown(controller.dispose);
      await rebuild.cachedHome(controller, first);
      await Future<void>.delayed(Duration.zero);
      final account = first.agenda.accountId;
      first.data.countGate = Completer<int>();
      final reading = first.agenda.unsyncedCount();
      await first.data.countStarted.future;
      final rejected = expectLater(reading, throwsA(isA<AgendaException>()));
      final recovering = controller.resumeSession();
      await factoryStarted.future;
      first.data.countGate!.complete(99);
      try {
        await rejected;
      } finally {
        if (failed) {
          factoryGate.completeError(StateError('合成工厂失败'));
        } else {
          factoryGate.complete(next);
        }
        await recovering;
      }
      await Future<void>.delayed(Duration.zero);
      expect(controller.agenda, same(failed ? first.agenda : next.agenda));
      expect(controller.agenda!.accountId, account);
      if (failed) {
        first.data.countGate = null;
        expect(await controller.agenda!.unsyncedCount(), 5);
      }
    });
  }

  test('后端重建关闭旧日程服务，同账号继任服务拒绝旧结果', () async {
    final first = _RebuildBackend()..dead = true;
    final next = _RebuildBackend();
    final controller = AppController(
      backend: first,
      backendFactory: () => next,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await rebuild.cachedHome(controller, first);
    await Future<void>.delayed(Duration.zero);
    final account = first.agenda.accountId;
    first.data.countGate = Completer<int>();
    final reading = first.agenda.unsyncedCount();
    await first.data.countStarted.future;
    final rejected = expectLater(
      reading,
      throwsA(
        isA<AgendaException>().having(
          (e) => e.failure,
          '旧实例结果',
          AgendaFailure.superseded,
        ),
      ),
    );
    await controller.resumeSession();
    first.data.countGate!.complete(99);
    await rejected;
    await Future<void>.delayed(Duration.zero);
    expect(controller.agenda, same(next.agenda));
    expect(next.agenda.accountId, account);
    expect(first.data.active, isFalse);
    await expectLater(
      first.agenda.openAccount(account!),
      throwsA(isA<AgendaException>()),
    );
  });

  test('已知账号缺少缓存密钥仍打开日程，换路线共用同一日程身份', () async {
    final accounts = _MissingKey(await support.savedAccounts());
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(controller.phase, AppPhase.home);
    expect(controller.agenda, same(backend.agenda));
    expect(await controller.agenda!.unsyncedCount(), 5);
    final id = backend.agenda.accountId;
    await controller.setRoutePolicy(RoutePolicy.webvpn);
    expect(controller.agenda!.accountId, id);
    expect(backend.data.accounts, [id]);
    expect(controller.localCacheError, isNotNull);
    await controller.logout(clearSavedCredential: true);
    expect(controller.agenda, isNull);
    expect(accounts.removals, 0);
    expect((await accounts.read())!.account!.id, id);
    await expectLater(
      backend.agenda.unsyncedCount(),
      throwsA(isA<AgendaException>()),
    );
  });
  test('日程损坏单独报告，不触发学校缓存恢复或丢失已核实账号', () async {
    final accounts = await support.savedAccounts();
    final backend = _Backend()
      ..data.openError = const AgendaException(AgendaFailure.corrupt);
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(controller.localAgendaFailure, AgendaFailure.corrupt);
    expect(controller.localCacheError, isNull);
    expect(controller.phase, AppPhase.home);
    expect((await accounts.read())!.account, isNotNull);
    await expectLater(
      controller.agenda!.unsyncedCount(),
      throwsA(isA<AgendaException>()),
    );
    expect(backend.data.accounts, hasLength(1));
  });
  test('共享身份重开日程后不保留冷启动旧打开的作废错误', () async {
    final backend = _Backend()..data.openGate = Completer<void>();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await backend.data.openStarted.future;
    final startup = controller.internalAgendaOpenFuture;
    final account = backend.agenda.accountId!;
    // 共享身份恢复直接重开同账号服务，旧打开随服务代次变化作废。
    final reopened = backend.agenda.openAccount(account);
    backend.data.openGate!.complete();
    await startup;
    await reopened;
    expect(await backend.agenda.unsyncedCount(), 5);
    expect(controller.localAgendaFailure, isNull);
  });
  test('学校缓存投影更新不遮蔽仍在打开的日程错误', () async {
    final backend = _Backend()
      ..data.openGate = Completer<void>()
      ..data.openError = const AgendaException(AgendaFailure.corrupt);
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    final epoch = controller.agendaProjectionEpoch;
    await controller.recoverSession(refreshHomeAfter: false);
    await controller.refreshHome(only: [FeatureId.signin]);
    expect(controller.agendaProjectionEpoch, greaterThan(epoch));
    backend.data.openGate!.complete();
    await controller.internalAgendaOpenFuture;
    expect(controller.localAgendaFailure, AgendaFailure.corrupt);
  });
  test('销毁后迟到打开会关闭，旧服务不能重新激活', () async {
    final backend = _Backend()..data.openGate = Completer<void>();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    await controller.initialize();
    controller.dispose();
    backend.data.openGate!.complete();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(backend.data.active, isFalse);
    await expectLater(
      backend.agenda.openAccount('old'),
      throwsA(isA<AgendaException>()),
    );
  });

  test('日程同步遇到云盘认证失败时触发 bhpan 会话恢复并重做一次', () async {
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.internalAgendaOpenFuture;
    final now = AgendaTime(
      rfc3339: '2026-11-10T08:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );

    backend.data.syncError = const UiError(
      code: UbaaErrorCode.permissionDenied,
      kind: UbaaErrorKind.authentication,
      title: '需要认证',
      message: '云盘授权失效',
    );
    var attempts = 0;
    backend.data.onSync = () {
      attempts++;
      if (attempts >= 2) backend.data.syncError = null;
    };
    final report = await controller.prepareAgendaSync(
      AgendaSyncAction.createConfirmed,
      now,
    )();
    expect(report.status, AgendaSyncStatus.upToDate);
    expect(backend.recoveredTargets, [RecoveryTarget.bhpan]);
    expect(backend.data.syncRuns, [
      AgendaSyncAction.createConfirmed,
      AgendaSyncAction.createConfirmed,
    ]);

    // 非认证错误（例如网络超时）不得触发会话恢复。
    backend.recoveredTargets.clear();
    backend.data.syncRuns.clear();
    backend.data.onSync = null;
    backend.data.syncError = const UiError(
      code: UbaaErrorCode.timeout,
      title: '超时',
      message: '连接超时',
    );
    await expectLater(
      controller.prepareAgendaSync(AgendaSyncAction.pull, now)(),
      throwsA(isA<UiError>()),
    );
    expect(backend.recoveredTargets, isEmpty);
    expect(backend.data.syncRuns, [AgendaSyncAction.pull]);
  });
}

class _Backend extends support.FakeRecoveryBackend
    implements
        AgendaProvider,
        OfflineCacheBackend,
        RequiredTargetSessionBackend {
  @override
  Future<void> openOfflineAccount(LocalAccount account, List<int> key) async {}
  @override
  Future<OfflineHomeRead> readCachedHome(RoutePolicy policy) async =>
      OfflineHomeRead([]);
  @override
  Future<void> deactivateOfflineAccount() async {}
  @override
  Future<void> clearOfflineAccount({required String accountId}) async {}
  final recoveredTargets = <RecoveryTarget>[];
  @override
  Future<RecoveredRouteSession> recoverTargetSession(
    RecoveryTarget target,
  ) async {
    recoveredTargets.add(target);
    return RecoveredRouteSession(
      route: ConnectionMode.direct,
      profile: UserSummary(username: username),
    );
  }

  @override
  Future<RecoveredRouteSession> recoverRequiredSession(FeatureId feature) =>
      recoverTargetSession(RecoveryTarget.fromFeature(feature));

  @override
  Future<RecoveredRouteSession> loginRequiredRoute(
    ConnectionMode route,
    LoginInput input,
  ) async => RecoveredRouteSession(
    route: route,
    profile: UserSummary(username: input.username),
  );
  final data = _Agenda();
  @override
  late final AgendaService agenda = AgendaService(data);
}

class _Agenda implements AgendaBackend, AgendaSyncBackend {
  final accounts = <String>[];
  Object? openError;
  Completer<int>? countGate;
  var countStarted = Completer<void>();
  Completer<void>? openGate;
  final openStarted = Completer<void>();
  bool active = false;
  Completer<void>? deactivateGate;
  Completer<void>? writeGate;
  final writeStarted = Completer<void>();
  int rows = 5;
  bool rejectPrepare = false;
  int localCompletions = 0;
  final syncRuns = <AgendaSyncAction>[];
  Object? syncError;
  void Function()? onSync;

  @override
  Future<bool> syncEnabled() async => true;

  @override
  AgendaSyncJob prepareSync(AgendaSyncAction action, AgendaTime now) {
    const denied = BackendException(UbaaErrorCode.updateRequired);
    if (rejectPrepare) throw denied;
    return () async {
      syncRuns.add(action);
      onSync?.call();
      if (syncError != null) throw syncError!;
      if (onSync != null) {
        return const AgendaSyncReport(
          status: AgendaSyncStatus.upToDate,
          pendingCount: 0,
          changedCount: 0,
        );
      }
      throw denied;
    };
  }

  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) async {
    localCompletions++;
  }

  @override
  Future<int> clearLocalData() async {
    if (!writeStarted.isCompleted) writeStarted.complete();
    await writeGate?.future;
    final count = rows;
    rows = 0;
    return count;
  }

  @override
  Future<void> openAccount(String id) async {
    accounts.add(id);
    if (!openStarted.isCompleted) openStarted.complete();
    await openGate?.future;
    if (openError != null) throw openError!;
    active = true;
  }

  @override
  Future<void> deactivate() async {
    await deactivateGate?.future;
    active = false;
  }

  @override
  Future<int> unsyncedCount() async {
    if (!countStarted.isCompleted) countStarted.complete();
    return countGate == null ? 5 : countGate!.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ObservedAccounts implements LocalAccountStore {
  _ObservedAccounts(this.delegate);
  final LocalAccountStore delegate;
  int removals = 0;
  @override
  Future<LocalAccountState?> read() => delegate.read();
  @override
  Future<LocalAccountState> retain(
    String username, {
    required bool retainSession,
  }) => delegate.retain(username, retainSession: retainSession);
  @override
  Future<Uint8List> cacheKey(LocalAccount account) =>
      delegate.cacheKey(account);
  final signedOut = Completer<void>();
  @override
  Future<void> signOut() async {
    await delegate.signOut();
    if (!signedOut.isCompleted) signedOut.complete();
  }

  @override
  Future<void> removeAccount(String id) async {
    removals++;
    await delegate.removeAccount(id);
  }
}

class _MissingKey extends _ObservedAccounts {
  _MissingKey(super.delegate);
  @override
  Future<Uint8List> cacheKey(LocalAccount account) async =>
      throw const SecureMaterialException();
}

class _RebuildBackend extends rebuild.Backend implements AgendaProvider {
  final data = _Agenda();
  @override
  late final AgendaService agenda = AgendaService(data);
}

class _SlowSignOut extends _MissingKey {
  _SlowSignOut(super.delegate, {this.skipCalls = 0});
  final int skipCalls;
  int calls = 0;
  final gate = Completer<void>();
  final started = Completer<void>();
  @override
  Future<void> signOut() async {
    // 新的登录前撤销已完成后，门控仍针对原用例的身份核实后关闭索引。
    if (calls++ < skipCalls) {
      await super.signOut();
      return;
    }
    if (!started.isCompleted) started.complete();
    await gate.future;
    await super.signOut();
  }
}
