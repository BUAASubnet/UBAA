import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart' as support;

void main() {
  test('首帧恢复之前研讨室用途选项可从缓存返回', () async {
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(() async {
      final recoveries = controller.internalRequiredRecoveryServices.values
          .toList();
      controller.dispose();
      await controller.internalDisposeBackendOnce(backend);
      for (final recovery in recoveries) {
        await recovery.settlement;
      }
    });
    await controller.initialize();
    FeatureResult? result;
    unawaited(controller.loadCgyyPurposes().then((value) => result = value));
    for (var i = 0; i < 100 && result == null; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(result, isNotNull);
    expect(result!.details.single.title, '已保存用途');
    expect(result!.evidence!.origin, DataOrigin.persisted);
    expect(backend.authCalls, 0);
  });

  test('首帧恢复之前学期和教学周选项可离线使用，明确刷新仍等待在线结果', () async {
    final backend = _Backend();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(() async {
      final recoveries = controller.internalRequiredRecoveryServices.values
          .toList();
      controller.dispose();
      await controller.internalDisposeBackendOnce(backend);
      for (final recovery in recoveries) {
        await recovery.settlement;
      }
    });
    await controller.initialize();
    FeatureResult? terms;
    unawaited(controller.loadAcademicTerms().then((value) => terms = value));
    for (var i = 0; i < 100 && terms == null; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(terms, isNotNull);
    expect(terms!.evidence!.origin, DataOrigin.persisted);
    final weeks = await controller.loadAcademicWeeks('2025-2026-1');
    expect(weeks.details.single.title, '第3周');
    expect(backend.authCalls, 0);
    controller.onHomeFirstFrame();
    final forced = await controller.loadAcademicTerms(forceRefresh: true);
    expect(forced.error, isNotNull);
  });

  test('loadAcademicWeeks 命中或未命中缓存不重复读盘，首页教学周使用 home 优先级', () async {
    final backend = _PriorityBackend();
    final traces = <ReadSchedulerTrace>[];
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
      onReadSchedulerTrace: traces.add,
    );
    addTearDown(() async {
      final recoveries = controller.internalRequiredRecoveryServices.values
          .toList();
      controller.dispose();
      await controller.internalDisposeBackendOnce(backend);
      for (final recovery in recoveries) {
        await recovery.settlement;
      }
    });
    await controller.initialize();
    await controller.recoverSession(refreshHomeAfter: false);
    controller.onHomeFirstFrame();
    await controller.loadAcademicWeeks('2025-2026-0');
    expect(
      backend.cacheQueries.where(
        (q) => q.view == FeatureQueryView.scheduleWeeks,
      ),
      hasLength(1),
    );

    // 触发首页周次读取时，scheduleTerms/scheduleWeeks 均应以 ReadPriority.home 调度。
    traces.clear();
    await controller.loadHomeSupplement(HomeSupplement.currentWeek);
    final weekTraces = traces.where(
      (t) =>
          t.kind == ReadSchedulerTraceKind.queued &&
          t.operation == ReadOperation.read &&
          t.lane == ReadLane.academic,
    );
    expect(weekTraces, hasLength(2));
    expect(weekTraces.every((t) => t.priority == ReadPriority.home), isTrue);
  });
}

class _PriorityBackend extends support.FakeRecoveryBackend
    implements
        FeatureQueryBackend,
        ProgressiveReadBackend,
        ConcurrentReadBackend,
        RequiredSessionBackend,
        OfflineCacheBackend,
        OfflineQueryBackend {
  final cacheQueries = <FeatureQuery>[];

  @override
  Future<void> openOfflineAccount(LocalAccount value, List<int> key) async {}

  @override
  Future<OfflineHomeRead> readCachedHome(RoutePolicy policy) async =>
      OfflineHomeRead(const []);

  @override
  Future<void> deactivateOfflineAccount() async {}

  @override
  Future<void> clearOfflineAccount({required String accountId}) async {}

  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    cacheQueries.add(query);
    return const OfflineQueryRead(null);
  }

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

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
  ) async => RecoveredRouteSession(
    route: route,
    profile: const UserSummary(username: 'fixture-user'),
  );

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '合成学期',
            presentation: TermPresentation(
              code: '2025-2026-1',
              selected: true,
              index: 1,
            ),
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      );
    }
    return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
  }
}

class _Backend
    implements
        UbaaBackend,
        FeatureQueryBackend,
        ProgressiveReadBackend,
        RequiredSessionBackend,
        OfflineCacheBackend,
        OfflineQueryBackend {
  LocalAccount? account;
  int authCalls = 0;
  @override
  Future<void> openOfflineAccount(LocalAccount value, List<int> key) async {
    account = value;
  }

  @override
  Future<OfflineHomeRead> readCachedHome(RoutePolicy policy) async =>
      OfflineHomeRead([]);
  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async => OfflineQueryRead(
    CachedFeatureProjection(
      feature: feature,
      query: query,
      accountId: account!.id,
      route: ConnectionMode.direct,
      fetchedAt: DateTime.utc(2026, 9, 1),
      complete: true,
      details: [
        FeatureDetail(
          title: query.view == FeatureQueryView.cgyyPurposeTypes
              ? '已保存用途'
              : query.view == FeatureQueryView.scheduleTerms
              ? '已保存学期'
              : '第3周',
        ),
      ],
    ),
  );
  @override
  Future<RecoveredRouteSession> recoverRequiredSession(
    FeatureId feature,
  ) async {
    authCalls++;
    throw const BackendException(UbaaErrorCode.networkError);
  }

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
