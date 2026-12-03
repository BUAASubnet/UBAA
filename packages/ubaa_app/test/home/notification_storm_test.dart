import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/recovery.dart' as support;

void main() {
  test('首页投影结果未变化时不产生3倍重入通知风暴', () async {
    final backend = _StormBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.attachHomePresentation();
    await controller.refreshHome();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    var notifications = 0;
    controller.addListener(() => notifications++);
    backend.projections = 0;

    // 触发一次 signin 首页来源更新，projectHomeTodos 返回相同空待办列表。
    await controller.refreshHome(only: [FeatureId.signin]);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    // 预期：开始加载 1 次 + 完成交付 1 次（投影未变化时不额外触发第 3 次）。
    expect(notifications, lessThanOrEqualTo(2));
    expect(backend.projections, lessThanOrEqualTo(2));

    // 无变化时的重复 notify（如重复 foreground=true 或内部 sync）不应再触发投影与通知。
    notifications = 0;
    final settledProjections = backend.projections;
    controller.setAppForeground(true);
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 0);
    expect(backend.projections, settledProjections);
  });

  test('无关领域（成绩、教室、图书馆、评教）读取不递增 agendaEpoch 也不触发首页投影', () async {
    final backend = _StormBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.attachHomePresentation();
    await controller.refreshHome();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    final initialEpoch = controller.agendaProjectionEpoch;
    final initialProjections = backend.projections;

    for (final feature in [
      FeatureId.grades,
      FeatureId.classroom,
      FeatureId.libbook,
      FeatureId.evaluation,
    ]) {
      await controller.refreshFeatureQuery(feature, const FeatureQuery());
      await controller.refreshHome(only: [feature]);
    }
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(controller.agendaProjectionEpoch, initialEpoch);
    expect(backend.projections, initialProjections);
  });

  test('整学期导入每周进度通知会合并节流，不每批触发全量通知', () async {
    final backend = _ImportStormBackend();
    final controller = AppController(
      backend: backend,
      localAccountStore: await support.savedAccounts(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await controller.recoverSession(refreshHomeAfter: false);

    var notifications = 0;
    controller.addListener(() => notifications++);

    await controller.saveScheduleSemester('2026-2027-1');

    // 20 周导入若不做节流，会至少触发 22+ 次通知；节流合并后应远小于周数。
    expect(notifications, lessThan(8));
    expect(
      controller.scheduleImports['2026-2027-1']?.status,
      ScheduleImportStatus.saved,
    );
  });

  test('刷新影响离线日程缓存的子视图（signin/judge/exam）应递增 agendaProjectionEpoch', () async {
    final backend = _StormBackend();
    final controller = AppController(backend: backend);
    addTearDown(controller.dispose);
    await controller.initialize();
    controller.attachHomePresentation();
    await controller.refreshHome();
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    var epoch = controller.agendaProjectionEpoch;

    for (final (feature, query) in [
      (
        FeatureId.signin,
        const FeatureQuery(view: FeatureQueryView.signinPending),
      ),
      (
        FeatureId.signin,
        const FeatureQuery(view: FeatureQueryView.signinCompleted),
      ),
      (FeatureId.judge, const FeatureQuery(view: FeatureQueryView.judgeDetail)),
      (
        FeatureId.exam,
        const FeatureQuery(view: FeatureQueryView.examNotArranged),
      ),
    ]) {
      await controller.refreshFeatureQuery(feature, query);
      expect(
        controller.agendaProjectionEpoch,
        greaterThan(epoch),
        reason: '$feature ${query.view} should advance agendaProjectionEpoch',
      );
      epoch = controller.agendaProjectionEpoch;
    }

    // 包含已过期项目的 judgeDetail 不会写回首页/日程待办缓存。
    await controller.refreshFeatureQuery(
      FeatureId.judge,
      const FeatureQuery(
        view: FeatureQueryView.judgeDetail,
        includeExpired: true,
      ),
    );
    expect(controller.agendaProjectionEpoch, epoch);
  });
}

class _StormBackend extends support.FakeRecoveryBackend
    implements FeatureQueryBackend, HomeTodoBackend {
  int projections = 0;
  int _counter = 0;

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;

  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic-storm');

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      FeatureResult.success(
        details: [FeatureDetail(title: '${feature.name}-${++_counter}')],
        resolvedRoute: ConnectionMode.direct,
      );

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async => FeatureResult.success(
    details: [FeatureDetail(title: '${feature.name}-${++_counter}')],
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<HomeTodoProjection> projectHomeTodos(HomeTodoRequest request) async {
    projections++;
    return HomeTodoProjection(const []);
  }
}

class _ImportStormBackend extends support.FakeRecoveryBackend
    implements ScheduleImportBackend, FeatureQueryBackend {
  @override
  Future<ScheduleImportTask> beginScheduleImport(String term) async =>
      _FastImportTask(term, 20);

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async => const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
}

class _FastImportTask implements ScheduleImportTask {
  _FastImportTask(this.term, this.total);
  final String term;
  final int total;
  int _done = 0;

  @override
  Future<ScheduleImportProgress> next() async {
    _done++;
    return ScheduleImportProgress(
      term: term,
      completedWeeks: _done,
      totalWeeks: total,
      finished: _done >= total,
      route: ConnectionMode.direct,
    );
  }

  @override
  void cancel() {}
}
