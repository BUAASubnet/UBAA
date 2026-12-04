import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/recovery.dart' as support;

void main() {
  test('按学期读取本地成绩并发执行，不按学期串行等待', () async {
    final backend = _ParallelGradesCacheBackend();
    final accounts = await support.savedAccounts();
    backend.owner = (await accounts.read())!.account!.id;
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();

    final gate = Completer<void>();
    backend.termGate = gate;
    final loading = controller.loadAllGrades();
    for (var i = 0; i < 30 && backend.startedTerms.length < 4; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(backend.startedTerms, hasLength(4));
    gate.complete();
    final aggregate = await loading;
    expect(aggregate.terms, hasLength(4));
  });

  test('启动恢复完成后 7 个首页功能不提交 lane=null 认证且不重复拉取路线与账号范围', () async {
    final backend = _TargetAuthWaterfallBackend();
    final traces = <ReadSchedulerTrace>[];
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
      onReadSchedulerTrace: traces.add,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.recoverSession();
    final routeCallsAtReady = backend.routeSettingsCalls;
    final scopeCallsAtReady = backend.accountScopeCalls;

    // 等待首页全部默认来源完成。
    for (
      var i = 0;
      i < 200 &&
          controller.homeSnapshots.entries
              .where(
                (e) => {
                  FeatureId.signin,
                  FeatureId.spoc,
                  FeatureId.judge,
                  FeatureId.ygdk,
                  FeatureId.exam,
                  FeatureId.bykc,
                  FeatureId.cgyy,
                }.contains(e.key),
              )
              .any(
                (e) =>
                    e.value.status == FeatureLoadStatus.loading ||
                    e.value.status == FeatureLoadStatus.idle,
              );
      i++
    ) {
      await Future<void>.delayed(Duration.zero);
    }

    // 启动恢复拿到有效会话后，后续目标恢复不应再出现全局独占 lane=null 的认证调度。
    final targetAuthTraces = traces.where(
      (t) =>
          t.kind == ReadSchedulerTraceKind.started &&
          t.operation == ReadOperation.authentication,
    );
    expect(
      targetAuthTraces.where((t) => t.lane == null),
      hasLength(lessThanOrEqualTo(1)),
    );
    // 7 个后续首页目标恢复阶段不应再重复调用 routeSettings / accountScope。
    expect(backend.routeSettingsCalls, routeCallsAtReady);
    expect(backend.accountScopeCalls, scopeCallsAtReady);
  });
}

class _ParallelGradesCacheBackend extends support.FakeRecoveryBackend
    implements OfflineQueryBackend {
  late String owner;
  Completer<void>? termGate;
  final startedTerms = <String>[];

  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    if (feature == FeatureId.schedule &&
        query.view == FeatureQueryView.scheduleTerms) {
      return OfflineQueryRead(
        CachedFeatureProjection(
          feature: FeatureId.schedule,
          query: query,
          accountId: owner,
          route: ConnectionMode.direct,
          fetchedAt: DateTime.utc(2026, 10, 1),
          complete: true,
          details: [
            for (final code in ['t1', 't2', 't3', 't4'])
              FeatureDetail(
                title: code,
                presentation: TermPresentation(
                  code: code,
                  selected: code == 't4',
                  index: 0,
                ),
              ),
          ],
        ),
      );
    }
    if (feature == FeatureId.grades && query.term != null) {
      startedTerms.add(query.term!);
      await termGate?.future;
      return OfflineQueryRead(
        CachedFeatureProjection(
          feature: FeatureId.grades,
          query: query,
          accountId: owner,
          route: ConnectionMode.direct,
          fetchedAt: DateTime.utc(2026, 10, 1),
          complete: true,
          overview: GradesTermOverview(
            requestTerm: query.term!,
            termCode: query.term!,
            grades: const [],
          ),
        ),
      );
    }
    return const OfflineQueryRead(null);
  }
}

class _TargetAuthWaterfallBackend extends support.FakeRecoveryBackend
    implements
        ProgressiveReadBackend,
        ConcurrentReadBackend,
        RequiredTargetSessionBackend,
        RouteSettingsBackend,
        AccountScopeBackend {
  int routeSettingsCalls = 0;
  int accountScopeCalls = 0;

  @override
  Future<BackendRouteSettings> routeSettings() async {
    routeSettingsCalls++;
    return const BackendRouteSettings(
      defaultPolicy: RoutePolicy.direct,
      activeRoutes: [ConnectionMode.direct],
    );
  }

  @override
  Future<AccountScope> accountScope() async {
    accountScopeCalls++;
    return AccountScope.initial;
  }

  @override
  Future<AccountScope> setCampusPreference(CampusPreference preference) async =>
      AccountScope.initial;

  @override
  Future<RecoveredRouteSession> recoverTargetSession(
    RecoveryTarget target,
  ) async => const RecoveredRouteSession(
    route: ConnectionMode.direct,
    profile: UserSummary(username: 'fixture-user'),
  );

  @override
  Future<RecoveredRouteSession> recoverRequiredSession(
    FeatureId feature,
  ) async => recoverTargetSession(RecoveryTarget.fromFeature(feature));

  @override
  Future<RecoveredRouteSession> loginRequiredRoute(
    ConnectionMode route,
    LoginInput input,
  ) async => const RecoveredRouteSession(
    route: ConnectionMode.direct,
    profile: UserSummary(username: 'fixture-user'),
  );

  @override
  Future<FeatureReadTask?> beginFeatureRead(
    FeatureId feature,
    FeatureQuery? query,
  ) async => null;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
}
