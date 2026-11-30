import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' as support;

const query = FeatureQuery(page: 2, term: 'synthetic-term');
final conflict = throwsA(
  isA<BackendException>().having(
    (e) => e.code,
    '冲突',
    UbaaErrorCode.operationConflict,
  ),
);
void main() {
  Future<AppController> setup(_Backend backend) async {
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.onHomeFirstFrame();
    await controller.recoverSession(refreshHomeAfter: false);
    await Future<void>.delayed(Duration.zero);
    return controller;
  }

  for (final (feature, view) in const [
    (FeatureId.schedule, FeatureQueryView.scheduleTerms),
    (FeatureId.grades, FeatureQueryView.gradesTerms),
    (FeatureId.exam, FeatureQueryView.examTerms),
  ]) {
    for (final invalidation in ['换账号', '换路线', '清缓存']) {
      test('$view $invalidation 后迟到的学期结果不能覆盖新结果', () async {
        final backend = _Backend();
        final controller = await setup(backend);
        final old = Completer<FeatureResult>();
        final started = Completer<void>();
        var reads = 0;
        backend.readTerms = () async {
          if (++reads == 1) {
            started.complete();
            return old.future;
          }
          return const FeatureResult.success(
            details: [FeatureDetail(title: '新学期')],
          );
        };
        final first = controller.loadAcademicTerms(feature: feature);
        await started.future;
        switch (invalidation) {
          case '换账号':
            await controller.logout();
            backend.username = 'second-fixture';
            controller.setUsername(backend.username);
            controller.setPassword('synthetic-password');
            await controller.submitLogin();
            expect(controller.user?.username, 'second-fixture');
          case '换路线':
            await controller.setRoutePolicy(RoutePolicy.webvpn);
          case '清缓存':
            await controller.clearBusinessCache(
              accountId: controller.cacheAccountId!,
            );
        }
        final fresh = await controller.loadAcademicTerms(feature: feature);
        expect(fresh.details.single.title, '新学期');
        old.complete(
          const FeatureResult.success(details: [FeatureDetail(title: '旧学期')]),
        );
        expect((await first).error?.code, UbaaErrorCode.operationConflict);
        expect(
          await controller.loadAcademicTerms(feature: feature),
          same(fresh),
        );
        expect(reads, 2);
      });
    }
  }

  test('打不开本地库仍可显式重建，安全密钥用后清零', () async {
    final backend = _RecoveryBackend();
    final controller = await setup(backend);
    expect(controller.localCacheError, isNotNull);
    await controller.clearBusinessCache(accountId: controller.cacheAccountId!);
    expect(backend.rebuilds, 1);
    expect(backend.keyWasValid, isTrue);
    expect(backend.receivedKey, everyElement(0));
    expect(controller.localCacheError, isNull);
    expect(controller.phase, AppPhase.home);
    expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.ready);
  });
  test('重建已清空但未可用时清除内存并保留保存失败提示', () async {
    final backend = _RecoveryBackend()..ready = false;
    final controller = await setup(backend);
    final result = await controller.clearBusinessCache(
      accountId: controller.cacheAccountId!,
    );
    expect(result.cacheReady, isFalse);
    expect(controller.businessCacheEpoch, 1);
    expect(controller.localCacheError, isNotNull);
    expect(controller.user, isNotNull);
  });
  test('待确认意图原样保留，清理不隐式取消或提交', () async {
    final backend = _Backend();
    final controller = await setup(backend);
    final intent = WriteIntent(
      intentId: 'synthetic',
      operation: WriteOperation.bykcSelectCourse,
      targetSummary: '合成目标',
      resolvedRoute: ConnectionMode.direct,
      warnings: const [],
      expiresAt: DateTime.now().add(const Duration(minutes: 2)),
      requestDigest: 'synthetic',
    );
    controller.writeCoordinator.setIntent(intent);
    expect(controller.canClearBusinessCache, isFalse);
    await expectLater(
      controller.clearBusinessCache(accountId: controller.cacheAccountId!),
      conflict,
    );
    expect(controller.writeCoordinator.intent, same(intent));
    expect(backend.clearCalls, 0);
  });
  test('清理保留登录和查询位置，取消迟到读取且不自动回填', () async {
    final backend = _Backend();
    final controller = await setup(backend);
    await controller.refreshFeatureQuery(FeatureId.classroom, query);
    final user = controller.user;
    final authCalls = backend.authCalls;
    final epoch = controller.readCacheEpoch;
    backend.readGate = Completer<FeatureResult>();
    final pending = controller.retryFeature(FeatureId.classroom);
    await backend.readStarted.future;
    backend.clearGate = Completer<void>();
    final clearing = controller.clearBusinessCache(
      accountId: controller.cacheAccountId!,
    );
    expect(controller.isClearingBusinessCache, isTrue);
    await controller.refreshHome();
    await controller.refreshFeatureQuery(
      FeatureId.schedule,
      const FeatureQuery(),
    );
    final calls = backend.readCalls;
    backend.clearGate!.complete();
    await clearing;
    backend.readGate!.complete(const FeatureResult.success(summary: '迟到内容'));
    await pending;
    expect(controller.user, same(user));
    expect(controller.phase, AppPhase.home);
    expect(controller.sessionRecoveryStatus, SessionRecoveryStatus.ready);
    expect(
      controller.snapshots[FeatureId.classroom]!.readContext!.hasSameQuery(
        query,
      ),
      isTrue,
    );
    expect(controller.snapshots[FeatureId.classroom]!.details, isEmpty);
    expect(controller.snapshots[FeatureId.classroom]!.summary, isNot('迟到内容'));
    expect(controller.readCacheEpoch, epoch);
    expect(controller.businessCacheEpoch, 1);
    expect(backend.readCalls, calls);
    expect(backend.authCalls, authCalls);
    expect(backend.signedIn, isTrue);
  });
  test('清理失败保留内容和查询且不留下永久loading', () async {
    final backend = _Backend();
    final controller = await setup(backend);
    await controller.refreshFeatureQuery(FeatureId.classroom, query);
    backend.readGate = Completer<FeatureResult>();
    final pending = controller.retryFeature(FeatureId.classroom);
    await backend.readStarted.future;
    backend.failClear = true;
    await expectLater(
      controller.clearBusinessCache(accountId: controller.cacheAccountId!),
      throwsA(isA<BackendException>()),
    );
    backend.readGate!.complete(const FeatureResult.empty());
    await pending;
    final snapshot = controller.snapshots[FeatureId.classroom]!;
    expect(snapshot.details.single.title, '合成教室');
    expect(snapshot.status, FeatureLoadStatus.stale);
    expect(controller.isClearingBusinessCache, isFalse);
    expect(controller.businessCacheEpoch, 0);
    expect(snapshot.readContext!.hasSameQuery(query), isTrue);
  });
  test('提交后维护失败仍清除内存并按报告反馈', () async {
    final backend = _Backend()
      ..maintenanceError = CacheMaintenanceFailure.capacity;
    final controller = await setup(backend);
    await controller.refreshFeatureQuery(FeatureId.classroom, query);
    final result = await controller.clearBusinessCache(
      accountId: controller.cacheAccountId!,
    );
    expect(result.maintenanceError, CacheMaintenanceFailure.capacity);
    expect(controller.snapshots[FeatureId.classroom]!.details, isEmpty);
    expect(controller.businessCacheEpoch, 1);
  });
  test('错误账号和正在恢复期间拒绝清理', () async {
    final backend = _Backend();
    final controller = await setup(backend);
    await expectLater(
      controller.clearBusinessCache(accountId: 'other'),
      conflict,
    );
    backend.gate = Completer<AuthStatus>();
    final recovery = controller.recoverSession(refreshHomeAfter: false);
    expect(
      (await controller.cacheUsage(
        accountId: controller.cacheAccountId!,
      )).entryCount,
      1,
    );
    await expectLater(
      controller.clearBusinessCache(accountId: controller.cacheAccountId!),
      conflict,
    );
    expect(backend.clearCalls, 0);
    backend.gate!.complete(AuthStatus.signedIn);
    await recovery;
  });
  test('清理期间禁止准备写入且不会自动提交，旧确认在退出后失效', () async {
    final backend = _Backend()..clearGate = Completer<void>();
    final controller = await setup(backend);
    final id = controller.cacheAccountId!;
    final clearing = controller.clearBusinessCache(accountId: id);
    var prepared = 0;
    expect(
      await controller.writeCoordinator.prepare(() async {
        prepared++;
        throw StateError('不得调用学校写入');
      }),
      isNull,
    );
    expect(prepared, 0);
    await controller.logout();
    backend.clearGate!.complete();
    await expectLater(clearing, conflict);
    expect(controller.phase, AppPhase.login);
    expect(controller.user, isNull);
    await expectLater(controller.clearBusinessCache(accountId: id), conflict);
  });
}

class _Backend extends support.FakeRecoveryBackend
    implements
        CacheManagementBackend,
        OfflineCacheBackend,
        FeatureQueryBackend {
  Completer<void>? clearGate;
  Completer<FeatureResult>? readGate;
  Future<FeatureResult> Function()? readTerms;
  final readStarted = Completer<void>();
  bool failClear = false;
  int clearCalls = 0;
  CacheMaintenanceFailure? maintenanceError;
  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    readCalls++;
    if (readTerms case final read?) {
      if (const {
        FeatureQueryView.scheduleTerms,
        FeatureQueryView.gradesTerms,
        FeatureQueryView.examTerms,
      }.contains(query.view)) {
        return read();
      }
    }
    if (readGate != null) {
      if (!readStarted.isCompleted) readStarted.complete();
      return readGate!.future;
    }
    return const FeatureResult.success(details: [FeatureDetail(title: '合成教室')]);
  }

  @override
  Future<CacheUsageSummary> cacheUsage({required String accountId}) async =>
      CacheUsageSummary(
        accountId: accountId,
        entryCount: 1,
        contentBytes: 20,
        databaseBytes: 4096,
        reusableBytes: 0,
        softLimitBytes: 50,
        hardLimitBytes: 100,
      );
  @override
  Future<CacheClearOutcome> clearBusinessCache({
    required String accountId,
  }) async {
    clearCalls++;
    await clearGate?.future;
    if (failClear) throw const BackendException(UbaaErrorCode.internalError);
    return CacheClearOutcome(
      compacted: maintenanceError == null,
      maintenanceError: maintenanceError,
    );
  }

  @override
  Future<void> openOfflineAccount(LocalAccount account, List<int> key) async {}
  @override
  Future<OfflineHomeRead> readCachedHome(RoutePolicy policy) async =>
      OfflineHomeRead([]);
  @override
  Future<void> deactivateOfflineAccount() async {}
  @override
  Future<void> clearOfflineAccount({required String accountId}) async {}
}

class _RecoveryBackend extends _Backend implements CacheRecoveryBackend {
  bool ready = true, keyWasValid = false;
  int rebuilds = 0;
  List<int>? receivedKey;
  @override
  Future<void> openOfflineAccount(LocalAccount account, List<int> key) async =>
      throw const BackendException(UbaaErrorCode.internalError);
  @override
  Future<CacheClearOutcome> clearOrRebuildBusinessCache({
    required LocalAccount account,
    required List<int> key,
  }) async {
    rebuilds++;
    receivedKey = key;
    keyWasValid = key.length == 32 && key.any((v) => v != 0);
    return CacheClearOutcome(
      compacted: true,
      cacheReady: ready,
      maintenanceError: ready ? null : CacheMaintenanceFailure.capacity,
    );
  }
}
