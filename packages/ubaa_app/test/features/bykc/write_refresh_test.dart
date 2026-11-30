import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import '../../recovery/backend_rebuild/fakes.dart' as rebuild;

const _limit = Duration(seconds: 5);
const _oldQuery = FeatureQuery(page: 1);
const _newQuery = FeatureQuery(page: 2);
const _chosen = FeatureQuery(view: FeatureQueryView.bykcChosenCourses);

void main() {
  test('选课后等到前台的刷新保留正在预读的新查询，并刷新首页已选', () async {
    final backend = _Backend();
    final controller = await _ready(backend);
    final preview = AsyncPause();
    Future<void>? query;
    try {
      await _commitInBackground(controller);
      backend.preview = preview;
      query = controller.refreshFeatureQuery(FeatureId.bykc, _newQuery);
      await preview.reached.timeout(_limit);
      controller.setAppForeground(true);
      await backend.chosenRead.reached.timeout(_limit);
    } finally {
      backend.chosenRead.release();
      preview.release();
      await query?.timeout(_limit);
    }
    expect(backend.queries.map((query) => (query.view, query.page)), [
      (FeatureQueryView.bykcChosenCourses, 0),
      (FeatureQueryView.summary, 2),
    ]);
    final snapshot = controller.snapshots[FeatureId.bykc]!;
    expect(snapshot.readContext?.hasSameQuery(_newQuery), isTrue);
    expect(snapshot.details.single.title, '合成课程第 2 页');
    expect(backend.commits, 1);
  });

  for (final signOut in [false, true]) {
    test('选课后台刷新在${signOut ? '退出' : '切换路线'}后丢弃', () async {
      final backend = _Backend();
      final controller = await _ready(backend);
      try {
        await _commitInBackground(controller);
        if (signOut) {
          await controller.logout().timeout(_limit);
          expect(controller.phase, AppPhase.login);
          controller.setUsername('fixture-other');
          controller.setPassword('fixture-password');
          await controller.submitLogin().timeout(_limit);
          expect(controller.displayUser?.username, 'fixture-other');
          backend.queries.clear();
        } else {
          await controller.setRoutePolicy(RoutePolicy.webvpn).timeout(_limit);
          expect(controller.loginForm.routePolicy, RoutePolicy.webvpn);
        }
        controller.setAppForeground(true);
        // 前台切换后排空排队刷新和读调度器的微任务。
        await Future<void>.delayed(Duration.zero);
        expect(backend.queries, isEmpty);
        expect(backend.commits, 1);
      } finally {
        backend.chosenRead.release();
      }
    });
  }
}

Future<AppController> _ready(_Backend backend) async {
  final controller = AppController(
    backend: backend,
    localAccountStore: await support.savedAccounts(),
  );
  addTearDown(controller.dispose);
  await rebuild.cachedHome(controller, backend).timeout(_limit);
  await controller.recoverSession(refreshHomeAfter: false).timeout(_limit);
  await controller
      .refreshFeatureQuery(FeatureId.bykc, _oldQuery)
      .timeout(_limit);
  expect(
    controller.snapshots[FeatureId.bykc]!.readContext?.hasSameQuery(_oldQuery),
    isTrue,
  );
  backend.queries.clear();
  return controller;
}

Future<void> _commitInBackground(AppController controller) async {
  controller.writeCoordinator.setIntent(rebuild.intent());
  controller.setAppForeground(false);
  final outcome = await controller.writeCoordinator.confirmForUi().timeout(
    _limit,
  );
  expect(outcome?.result?.success, isTrue);
}

class _Backend extends rebuild.QueryBackend
    implements
        CacheWriteBackend,
        OfflineQueryBackend,
        PinnedWriteReadbackBackend {
  final chosenRead = AsyncPause();
  AsyncPause? preview;
  int commits = 0;

  @override
  Future<void> login(LoginInput input) async {
    username = input.username;
    await super.login(input);
  }

  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async {
    if (feature == FeatureId.bykc && query.hasSameParameters(_newQuery)) {
      await preview?.pause();
    }
    return const OfflineQueryRead(null);
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    if (feature != FeatureId.bykc) return const FeatureResult.empty();
    queries.add(query);
    if (query.hasSameParameters(_chosen) &&
        queries.where((item) => item.hasSameParameters(_chosen)).length == 1) {
      await chosenRead.pause();
    }
    return FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      details: [FeatureDetail(title: '合成课程第 ${query.page} 页')],
    );
  }

  @override
  Future<WriteCommitResult> commitWriteWithCache(
    String intentId, {
    required String accountId,
  }) async {
    commits++;
    return const WriteCommitResult(
      operation: WriteOperation.bykcSelectCourse,
      success: true,
      outcomeUnknown: false,
      message: '合成选课成功',
      resolvedRoute: ConnectionMode.direct,
    );
  }

  @override
  Future<FeatureResult> readAfterWriteOnRoute(
    WriteOperation operation, {
    required ConnectionMode route,
    FeatureQuery? query,
  }) async => FeatureResult.empty(resolvedRoute: route);
}
