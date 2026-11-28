import 'package:clock/clock.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/recovery.dart';

import '../../cache/query_test.dart' show until;

const _term = 'term';
const _date = '2026-10-26';
const _lab = '后选实验课';
const _weekQuery = FeatureQuery(
  view: FeatureQueryView.scheduleWeek,
  term: _term,
  week: 8,
);

void main() {
  test('首页采用学习页的周课表，午后还有实验时保留今日', () async {
    await withClock(Clock.fixed(DateTime.utc(2026, 10, 26, 4)), () async {
      final backend = _Backend()..hasLab = true;
      final controller = AppController(backend: backend)
        ..attachHomePresentation();
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.refreshFeatureQuery(FeatureId.schedule, _weekQuery);
      await controller.refreshHomePage();

      final day = controller.homeState.schedule;
      expect(day.date, _date);
      expect(day.snapshot.details.map((detail) => detail.title), [_lab]);
      expect(
        controller.snapshots[FeatureId.schedule]!.details.single.title,
        _lab,
      );
      expect(backend.summaryReads, 0);
    });
  });

  test('首页从学习页整学期同步的结果补上当天实验课', () async {
    await withClock(Clock.fixed(DateTime.utc(2026, 10, 26, 4)), () async {
      final backend = _Backend();
      final accounts = await savedAccounts();
      backend._account = (await accounts.read())!.account!.id;
      final controller = AppController(
        backend: backend,
        localAccountStore: accounts,
      )..attachHomePresentation();
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.recoverSession(refreshHomeAfter: false);
      await until(() => backend.imports == 1);
      await controller.refreshFeatureQuery(FeatureId.schedule, _weekQuery);
      await until(() => controller.homeState.schedule.tomorrow);

      backend.addLabOnImport = true;
      await controller.saveScheduleSemester(_term);
      await controller.internalFlushHomeProjection();

      final day = controller.homeState.schedule;
      expect(day.date, _date);
      expect(day.snapshot.details.single.title, _lab);
      expect(
        controller.snapshots[FeatureId.schedule]!.details.single.title,
        _lab,
      );
      expect(backend.imports, 2);
    });
  });

  test('课表在登录时和超过四小时后更新，失败后不连续重试', () async {
    var now = DateTime.utc(2026, 10, 26, 4);
    await withClock(Clock(() => now), () async {
      final backend = _Backend();
      final controller = AppController(
        backend: backend,
        localAccountStore: await savedAccounts(),
        credentialVault: MemoryCredentialVault(),
      )..attachHomePresentation(visible: false);
      addTearDown(controller.dispose);
      await controller.initialize();
      await controller.recoverSession(refreshHomeAfter: false);
      await until(() => backend.imports == 1);

      Future<void> foregroundAfter(Duration elapsed) async {
        controller.setAppForeground(false);
        now = now.add(elapsed);
        controller.setAppForeground(true);
        await Future<void>.delayed(Duration.zero);
      }

      await foregroundAfter(const Duration(hours: 4));
      expect(backend.imports, 1);
      backend.failImport = true;
      await foregroundAfter(const Duration(minutes: 1));
      await until(
        () =>
            controller.scheduleImports[_term]?.status ==
            ScheduleImportStatus.failed,
      );
      expect(backend.imports, 2);
      await foregroundAfter(const Duration(minutes: 1));
      expect(backend.imports, 2);

      backend.failImport = false;
      controller.setUsername(backend.username);
      controller.setPassword('fixture-password');
      controller.setRememberPassword(true);
      controller.setAutoLogin(true);
      await controller.submitLogin(preserveHome: true);
      expect(backend.loginCalls, 1);
      await until(() => backend.imports == 3);

      await controller.recoverSession(refreshHomeAfter: false);
      expect(backend.imports, 3);
      backend.signedIn = false;
      await controller.recoverSession(refreshHomeAfter: false);
      expect(backend.loginCalls, 2);
      await until(() => backend.imports == 4);
    });
  });

  testWidgets('没有本地存储时前台定时读取的周课表也更新两处展示', (tester) async {
    var now = DateTime.utc(2026, 10, 26, 4);
    await withClock(Clock(() => now), () async {
      final backend = _Backend();
      final controller = AppController(backend: backend)
        ..attachHomePresentation();
      try {
        await controller.initialize();
        await controller.refreshFeatureQuery(FeatureId.schedule, _weekQuery);
        await tester.pump();
        expect(controller.homeState.schedule.tomorrow, isTrue);

        now = now.add(const Duration(hours: 4, minutes: 1));
        backend.hasLab = true;
        await tester.pump(const Duration(minutes: 1));
        expect(controller.homeState.schedule.date, _date);
        expect(
          controller.homeState.schedule.snapshot.details.single.title,
          _lab,
        );
        expect(
          controller.snapshots[FeatureId.schedule]!.details.single.title,
          _lab,
        );

        backend.hasLab = false;
        await controller.refreshFeatureQuery(FeatureId.schedule, _weekQuery);
        await tester.pump();
        expect(controller.homeState.schedule.tomorrow, isTrue);
      } finally {
        controller.dispose();
      }
    });
  });
}

class _Backend extends FakeRecoveryBackend
    implements FeatureQueryBackend, OfflineQueryBackend, ScheduleImportBackend {
  int summaryReads = 0, imports = 0;
  bool hasLab = false, addLabOnImport = false, failImport = false;
  String? _account;

  static const _terms = [
    FeatureDetail(
      title: '学期',
      presentation: TermPresentation(code: _term, selected: true, index: 1),
    ),
  ];
  static const _weeks = [
    FeatureDetail(
      title: '第八周',
      presentation: WeekPresentation(
        requestTerm: _term,
        responseTerm: _term,
        number: 8,
        current: true,
        startDate: _date,
        endDate: '2026-11-01',
      ),
    ),
  ];

  List<FeatureDetail> _rows(FeatureQuery query) => switch (query.view) {
    FeatureQueryView.scheduleTerms => _terms,
    FeatureQueryView.scheduleWeeks => _weeks,
    FeatureQueryView.scheduleWeek when hasLab => const [
      FeatureDetail(
        title: _lab,
        presentation: ScheduleCoursePresentation(
          courseCode: 'lab',
          dayOfWeek: 1,
          beginTime: '14:00',
          endTime: '16:30',
        ),
      ),
    ],
    _ => const [],
  };

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.schedule) return super.loadFeature(feature);
    summaryReads++;
    return const FeatureResult.success(
      details: [
        FeatureDetail(
          title: '上午理论课',
          presentation: TodayCoursePresentation(time: '09:30–11:00'),
        ),
      ],
    );
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async => FeatureResult.success(
    details: feature == FeatureId.schedule ? _rows(query) : const [],
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<OfflineQueryRead> readCachedQuery(
    FeatureId feature,
    FeatureQuery query,
    RoutePolicy policy,
  ) async => feature != FeatureId.schedule || _account == null
      ? const OfflineQueryRead(null)
      : OfflineQueryRead(
          CachedFeatureProjection(
            feature: feature,
            accountId: _account!,
            route: ConnectionMode.direct,
            fetchedAt: clock.now(),
            complete: true,
            query: query,
            details: _rows(query),
          ),
        );

  @override
  Future<ScheduleImportTask> beginScheduleImport(String term) async {
    imports++;
    return _Import(() {
      if (failImport) throw const BackendException(UbaaErrorCode.networkError);
      if (addLabOnImport) hasLab = true;
    });
  }
}

class _Import implements ScheduleImportTask {
  _Import(this.save);
  final void Function() save;

  @override
  Future<ScheduleImportProgress> next() async {
    save();
    return const ScheduleImportProgress(
      term: _term,
      completedWeeks: 1,
      totalWeeks: 1,
      finished: true,
      route: ConnectionMode.direct,
    );
  }

  @override
  void cancel() {}
}
