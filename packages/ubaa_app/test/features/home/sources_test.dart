import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/controller/fakes.dart' show FixtureQueryBackend;
import 'package:ubaa_test_support/recovery.dart' as recovery;

void _registerHomeSourceTests() {
  test('历史学期考试查询与首页当前学期读取互不覆盖', () async {
    final backend = _HomeSourcesBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refreshHome(only: [FeatureId.exam]);
    final currentTerm = controller.homeSnapshots[FeatureId.exam];
    const oldTerm = FeatureQuery(
      view: FeatureQueryView.examArranged,
      term: 'synthetic-old-term',
    );
    await controller.refreshFeatureQuery(FeatureId.exam, oldTerm);
    expect(controller.homeSnapshots[FeatureId.exam], same(currentTerm));
    final history = controller.snapshots[FeatureId.exam];
    await controller.refreshHome(only: [FeatureId.exam]);
    expect(controller.snapshots[FeatureId.exam], same(history));
    expect(
      controller.snapshots[FeatureId.exam]!.readContext!.query!.term,
      'synthetic-old-term',
    );
    expect(
      controller.homeSnapshots[FeatureId.exam]!.readContext!.query,
      isNull,
    );
  });

  test('领域新查询不丢弃并行的首页默认结果，也不回写覆盖领域', () async {
    final backend = _HomeSourcesBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refreshHome(only: [FeatureId.spoc]);
    final gate = Completer<FeatureResult>();
    backend.defaultPending = gate;
    final home = controller.refreshHome(only: [FeatureId.spoc]);
    await controller.refreshFeatureQuery(
      FeatureId.spoc,
      const FeatureQuery(
        view: FeatureQueryView.spocDetail,
        assignmentId: 'detail',
      ),
    );
    gate.complete(
      const FeatureResult.success(
        details: [FeatureDetail(title: '合成新首页作业')],
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    await home;
    expect(
      controller.homeSnapshots[FeatureId.spoc]!.status,
      FeatureLoadStatus.success,
    );
    expect(
      controller.homeSnapshots[FeatureId.spoc]!.details.single.title,
      '合成新首页作业',
    );
    expect(
      controller.snapshots[FeatureId.spoc]!.readContext!.query!.view,
      FeatureQueryView.spocDetail,
    );
    await controller.logout();
    expect(
      controller.homeSnapshots.values.every(
        (snapshot) => snapshot.details.isEmpty,
      ),
      isTrue,
    );
  });

  test('首页额外读取合并同代请求，不覆盖领域当前查询', () async {
    final gate = Completer<FeatureResult>();
    final backend = _HomeSourcesBackend()..pending = gate;
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.refreshHome(only: [FeatureId.bykc]);
    final before = controller.snapshots[FeatureId.bykc];
    final a = controller.loadHomeSupplement(HomeSupplement.bykcChosen);
    final b = controller.loadHomeSupplement(HomeSupplement.bykcChosen);
    expect(backend.queries, hasLength(1));
    gate.complete(
      const FeatureResult.success(
        details: [FeatureDetail(title: '合成已选')],
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    expect((await a).details, hasLength(1));
    expect(await b, same(await a));
    await controller.loadHomeSupplement(HomeSupplement.bykcChosen);
    expect(backend.queries, hasLength(1));
    expect(controller.snapshots[FeatureId.bykc], same(before));
  });
  test('首页补充来源失败后可以再次非强制读取', () async {
    final backend = _HomeSourcesBackend()..pending = Completer<FeatureResult>();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();

    final first = controller.loadHomeSupplement(HomeSupplement.bykcChosen);
    backend.pending!.completeError(
      const BackendException(UbaaErrorCode.networkError),
    );
    expect((await first).error?.code, UbaaErrorCode.networkError);
    backend.pending = null;

    final recovered = await controller.loadHomeSupplement(
      HomeSupplement.bykcChosen,
    );
    expect(recovered.error, isNull);
    expect(recovered.details.single.title, '合成详情');
    expect(backend.queries, hasLength(2));
  });
  test('首页新代请求不被旧代完成清掉，注销后不允许额外读', () async {
    final old = Completer<FeatureResult>(), fresh = Completer<FeatureResult>();
    final backend = _HomeSourcesBackend()..pending = old;
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    final a = controller.loadHomeSupplement(HomeSupplement.cgyyOrders);
    await controller.refreshHome();
    backend.pending = fresh;
    final b = controller.loadHomeSupplement(HomeSupplement.cgyyOrders);
    old.complete(const FeatureResult.empty());
    expect((await a).error?.code, UbaaErrorCode.operationConflict);
    final c = controller.loadHomeSupplement(HomeSupplement.cgyyOrders);
    expect(backend.queries, hasLength(2));
    fresh.complete(
      const FeatureResult.empty(resolvedRoute: ConnectionMode.webvpn),
    );
    expect((await b).resolvedRoute, ConnectionMode.webvpn);
    expect(await c, same(await b));
    await controller.logout();
    expect(
      (await controller.loadHomeSupplement(
        HomeSupplement.cgyyOrders,
      )).error?.code,
      UbaaErrorCode.authenticationRequired,
    );
    expect(backend.queries, hasLength(2));
  });
  test('首页周次先交付，后台补取同周课表完成后使日程重新投影', () async {
    final backend = _HomeSourcesBackend()
      ..weekGate = Completer<FeatureResult>();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    final week = await controller.loadHomeSupplement(
      HomeSupplement.currentWeek,
    );
    expect(week.details.single.presentation, isA<WeekPresentation>());
    expect(controller.currentAgendaTerm, 'synthetic-term');
    await Future<void>.delayed(Duration.zero);
    expect(backend.queries.last.view, FeatureQueryView.scheduleWeek);
    expect(backend.queries.last.term, 'synthetic-term');
    expect(backend.queries.last.week, 12);
    final epoch = controller.agendaProjectionEpoch;
    backend.weekGate!.complete(
      const FeatureResult.success(
        resolvedRoute: ConnectionMode.direct,
        details: [FeatureDetail(title: '合成周课表')],
      ),
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.agendaProjectionEpoch, greaterThan(epoch));
  });
  test('当前周完整缓存已存在时后台投影复用缓存，不额外请求周表', () async {
    final accounts = await recovery.savedAccounts();
    final backend = _CachedWeekBackend()
      ..owner = (await accounts.read())!.account!.id;
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.recoverSession(refreshHomeAfter: false);
    await controller.loadHomeSupplement(HomeSupplement.currentWeek);
    await Future<void>.delayed(Duration.zero);
    expect(backend.cachedWeeks, 1);
    expect(
      backend.queries.where((q) => q.view == FeatureQueryView.scheduleWeek),
      isEmpty,
    );
    expect(controller.currentAgendaTerm, 'synthetic-term');
  });
  test('Auto模式后台周表仅复用当前教学周的实际路线缓存', () async {
    final accounts = await recovery.savedAccounts();
    final backend = _CachedWeekBackend()
      ..owner = (await accounts.read())!.account!.id
      ..cachedRoute = ConnectionMode.webvpn;
    final controller = AppController(
      backend: backend,
      localAccountStore: accounts,
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.recoverSession(refreshHomeAfter: false);
    await controller.loadHomeSupplement(HomeSupplement.currentWeek);
    await Future<void>.delayed(Duration.zero);
    expect(controller.currentAgendaRoute, ConnectionMode.direct);
    expect(backend.cachePolicies.last, RoutePolicy.direct);
    expect(
      backend.queries.where((q) => q.view == FeatureQueryView.scheduleWeek),
      hasLength(1),
    );
  });
  for (final transition in ['换路线', '退出']) {
    test('后台完整周课表$transition后完成不能刷新新日程投影', () async {
      final backend = _HomeSourcesBackend()
        ..weekGate = Completer<FeatureResult>();
      final controller = AppController(backend: backend);
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.loadHomeSupplement(HomeSupplement.currentWeek);
      await Future<void>.delayed(Duration.zero);
      expect(backend.queries.last.view, FeatureQueryView.scheduleWeek);
      if (transition == '换路线') {
        await controller.setRoutePolicy(RoutePolicy.webvpn);
      } else {
        await controller.logout();
      }
      final epoch = controller.agendaProjectionEpoch;
      backend.weekGate!.complete(
        const FeatureResult.success(resolvedRoute: ConnectionMode.direct),
      );
      await Future<void>.delayed(Duration.zero);
      expect(controller.agendaProjectionEpoch, epoch);
      expect(controller.currentAgendaTerm, isEmpty);
    });
  }
  test('首页学校来源完成后使已打开日程重新查询学校缓存', () async {
    final controller = AppController(backend: _HomeSourcesBackend());
    addTearDown(controller.dispose);
    await controller.initialize();
    final epoch = controller.agendaProjectionEpoch;
    await controller.refreshHome(only: [FeatureId.signin]);
    expect(controller.agendaProjectionEpoch, greaterThan(epoch));
  });
  test('首页周次使用明确当前学期，未标当前周不能猜第一周', () async {
    final backend = _HomeSourcesBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    final result = await controller.loadHomeSupplement(
      HomeSupplement.currentWeek,
    );
    expect(backend.queries.map((q) => q.view), [
      FeatureQueryView.scheduleTerms,
      FeatureQueryView.scheduleWeeks,
    ]);
    expect(backend.queries.last.term, 'synthetic-term');
    expect(result.details.single.presentation, isA<WeekPresentation>());
    expect((result.details.single.presentation as WeekPresentation).number, 12);
    backend.noCurrentWeek = true;
    final missing = await controller.loadHomeSupplement(
      HomeSupplement.currentWeek,
      forceRefresh: true,
    );
    expect(missing.isEmpty, isTrue);
  });
}

class _HomeSourcesBackend extends FixtureQueryBackend {
  _HomeSourcesBackend() : super(onQuery: (_, _) => const FeatureResult.empty());
  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;
  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic-home');
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      defaultPending?.future ??
      const FeatureResult.success(details: [FeatureDetail(title: '合成首页来源')]);
  Completer<FeatureResult>? defaultPending;
  final queries = <FeatureQuery>[];
  Completer<FeatureResult>? pending;
  bool noCurrentWeek = false;
  String weekStartDate = '2026-03-23';
  Completer<FeatureResult>? weekGate;
  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    queries.add(query);
    if (pending case final gate?) return gate.future;
    if (query.view == FeatureQueryView.scheduleWeek && weekGate != null)
      return weekGate!.future;
    if (query.view == FeatureQueryView.scheduleTerms)
      return const FeatureResult.success(
        details: [
          FeatureDetail(
            title: '合成学期',
            presentation: TermPresentation(
              code: 'synthetic-term',
              selected: true,
              index: 1,
            ),
          ),
        ],
      );
    if (query.view == FeatureQueryView.scheduleWeeks)
      return FeatureResult.success(
        details: [
          FeatureDetail(
            title: '合成周',
            presentation: WeekPresentation(
              requestTerm: 'synthetic-term',
              responseTerm: 'synthetic-term',
              number: 12,
              current: !noCurrentWeek,
              startDate: weekStartDate,
              endDate: '2026-03-29',
            ),
          ),
        ],
        resolvedRoute: ConnectionMode.direct,
      );
    return const FeatureResult.success(details: [FeatureDetail(title: '合成详情')]);
  }
}

void main() {
  _registerHomeSourceTests();
  for (final (entry, previous) in [
    ('课表重试', '失败'),
    ('首页周次重试', '失败'),
    ('教务教学周重载', '失败'),
    ('教务教学周重载', '缺失'),
    ('教务教学周重载', '日期无效'),
    ('返回首页', '缺失'),
  ]) {
    test('$entry恢复$previous的首页教学周并更新待办', () async {
      await withClock(Clock.fixed(DateTime.utc(2026, 3, 24, 4)), () async {
        final backend = _WeekRecoveryBackend()
          ..failWeeks = previous == '失败'
          ..noCurrentWeek = previous == '缺失';
        if (previous == '日期无效') backend.weekStartDate = '2026-03-30';
        final controller = AppController(backend: backend);
        addTearDown(controller.dispose);
        await controller.initialize();
        controller.attachHomePresentation();
        await Future<void>.delayed(Duration.zero);

        expect(controller.homeState.week?.details, isEmpty);
        expect(
          controller.homeState.week?.error?.code,
          previous == '失败' ? UbaaErrorCode.networkError : isNull,
        );
        expect(controller.homeState.todos, isEmpty);
        expect(
          controller.homeSnapshots[FeatureId.ygdk]?.status,
          FeatureLoadStatus.failure,
        );
        final initialYgdkReads = backend.ygdkReads;
        final initialWeeksReads = backend.weeksReads;
        backend
          ..failWeeks = false
          ..noCurrentWeek = false
          ..weekStartDate = '2026-03-23';

        switch (entry) {
          case '课表重试':
            await controller.retryHomeSource(FeatureId.schedule);
          case '首页周次重试':
            await controller.loadHomeSupplement(
              HomeSupplement.currentWeek,
              forceRefresh: true,
            );
          case '教务教学周重载' || '返回首页':
            if (entry == '返回首页') controller.setHomeVisible(false);
            await controller.loadAcademicWeeks(
              'synthetic-term',
              forceRefresh: true,
            );
            if (entry == '返回首页') {
              expect(backend.ygdkReads, initialYgdkReads);
              controller.setHomeVisible(true);
            }
        }
        await Future<void>.delayed(Duration.zero);

        expect(
          controller.homeState.week?.details.map(
            (detail) => detail.presentation,
          ),
          [isA<WeekPresentation>().having((week) => week.number, '周次', 12)],
        );
        expect(backend.weeksReads, initialWeeksReads + 1);
        expect(backend.ygdkReads, initialYgdkReads + 1);
        expect(controller.homeState.todos.single.title, '本周阳光打卡');
      });
    });
  }
}

class _WeekRecoveryBackend extends _HomeSourcesBackend
    implements HomeTodoBackend {
  int ygdkReads = 0;
  int weeksReads = 0;
  bool failWeeks = false;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.ygdk) return super.loadFeature(feature);
    if (++ygdkReads == 1) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    return const FeatureResult.success(
      overview: YgdkOverview(
        classifyId: 1,
        classifyName: '合成分类',
        defaultItemId: 1,
        defaultItemName: '合成项目',
        termCount: 0,
        weekCount: 0,
      ),
      resolvedRoute: ConnectionMode.direct,
    );
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (query.view == FeatureQueryView.scheduleWeeks) {
      weeksReads++;
      if (failWeeks) {
        throw const BackendException(UbaaErrorCode.networkError);
      }
    }
    return super.loadFeatureQuery(feature, query);
  }

  @override
  Future<HomeTodoProjection> projectHomeTodos(HomeTodoRequest request) async =>
      HomeTodoProjection([
        if (request.currentWeek != null &&
            request.snapshots[FeatureId.ygdk]?.overview is YgdkOverview)
          HomeTodo(
            id: 'ygdk:synthetic-week',
            feature: FeatureId.ygdk,
            title: '本周阳光打卡',
            subtitle: '',
            statusLabel: '',
            timeLabel: '',
            sortTime: request.now,
          ),
      ]);
}

class _CachedWeekBackend extends _HomeSourcesBackend
    implements OfflineQueryBackend {
  late String owner;
  int cachedWeeks = 0;
  ConnectionMode cachedRoute = ConnectionMode.direct;
  final cachePolicies = <RoutePolicy>[];
  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'fixture-user');
  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    if (query.view != FeatureQueryView.scheduleWeek)
      return OfflineQueryRead(null);
    cachedWeeks++;
    cachePolicies.add(policy);
    return OfflineQueryRead(
      CachedFeatureProjection(
        feature: FeatureId.schedule,
        query: query,
        accountId: owner,
        route: cachedRoute,
        fetchedAt: DateTime(2026, 3, 24),
        complete: true,
        details: const [FeatureDetail(title: '本地周课表')],
      ),
    );
  }
}
