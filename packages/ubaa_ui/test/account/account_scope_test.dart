import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/profile.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/src/features/course_hub/study_landing.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/home_shell_harness.dart';

void main() {
  testWidgets('设置显示自动识别和生效范围，并提交所选校区', (tester) async {
    tester.view.physicalSize = const Size(390, 1300);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final changed = <CampusPreference>[];
    const scope = AccountScope(
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.hangzhou,
      campusPreference: CampusPreference.beijing,
    );
    Future<void> select(CampusPreference preference) async {
      changed.add(preference);
    }

    Future<void> mount(AccountScope scope) => tester.pumpWidget(
      MaterialApp(
        home: AccountScopeScope(
          controls: AccountScopeControls(
            scope: scope,
            onCampusPreferenceChanged: select,
          ),
          child: Scaffold(
            body: ProfileView(
              user: null,
              routePolicy: RoutePolicy.auto,
              onRoutePolicyChanged: (_) {},
              onLogout: () async {},
              onLogoutAndClearAccount: () async {},
              activeRoutes: const [ConnectionMode.direct],
              settingsOnly: true,
            ),
          ),
        ),
      ),
    );

    await mount(scope);
    final auto = find.byKey(const ValueKey('campus-preference-auto'));
    final beijing = find.byKey(const ValueKey('campus-preference-beijing'));
    final hangzhou = find.byKey(const ValueKey('campus-preference-hangzhou'));
    expect(find.text('校区设置'), findsOneWidget);
    expect(find.text('当前自动识别为杭州校区'), findsOneWidget);
    expect(find.text('当前生效：研究生 · 北京校区'), findsOneWidget);
    expect(tester.widget<ListTile>(beijing).selected, isTrue);
    await tester.tap(hangzhou);
    expect(changed, [CampusPreference.hangzhou]);

    await mount(scope.copyWith(campusPreference: CampusPreference.auto));
    expect(tester.widget<ListTile>(auto).selected, isTrue);
    expect(find.text('当前生效：研究生 · 杭州校区'), findsOneWidget);
  });

  testWidgets('切换校区同步过滤首页最近入口和校园页', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final fixture = ShellFixture(
      snapshots: {
        for (final feature in FeatureId.values)
          feature: FeatureSnapshot(feature: feature),
      },
      placePreferences: const {UiPlaceKeys.homeShortcuts: 'cgyy,grades'},
    );

    Future<void> mount(AccountScope? scope) async {
      final shell = fixture.build();
      await tester.pumpWidget(
        MaterialApp(
          home: scope == null
              ? shell
              : AccountScopeScope(
                  controls: AccountScopeControls(scope: scope),
                  child: shell,
                ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> open(String tab) async {
      await tester.tap(find.byKey(ValueKey('tab-$tab')));
      await tester.pumpAndSettle();
    }

    final recent = find.byKey(const ValueKey('recent-cgyy'));
    final campus = find.text(FeatureId.cgyy.title);
    await mount(null);
    expect(recent, findsOneWidget);
    await mount(AccountScope.initial);
    await open('校园');
    expect(campus, findsOneWidget);

    await mount(const AccountScope(detectedCampus: CampusArea.hangzhou));
    expect(campus, findsNothing);
    await open('首页');
    expect(recent, findsNothing);
    expect(find.byKey(const ValueKey('recent-grades')), findsOneWidget);

    await mount(
      const AccountScope(
        detectedCampus: CampusArea.hangzhou,
        campusPreference: CampusPreference.beijing,
      ),
    );
    expect(recent, findsOneWidget);
    await open('校园');
    expect(campus, findsOneWidget);
  });

  testWidgets('研究生账号在首页、校园页、学习页和日程页隐藏本科专属入口并保留评教', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final now = DateTime.utc(2026, 11, 5, 9);
    final homeState = HomeState(
      now: now,
      projected: true,
      schedule: HomeScheduleState(
        date: '2026-11-05',
        snapshot: FeatureSnapshot(feature: FeatureId.schedule),
      ),
      week: FeatureResult.failure(
        const UiError(
          code: UbaaErrorCode.networkError,
          title: '网络异常',
          message: '合成周次失败',
        ),
      ),
      sources: {
        for (final f in FeatureId.values) f: FeatureSnapshot(feature: f),
        FeatureId.bykc: const FeatureSnapshot(
          feature: FeatureId.bykc,
          status: FeatureLoadStatus.failure,
          error: UiError(
            code: UbaaErrorCode.networkError,
            title: '网络异常',
            message: '博雅失败',
          ),
        ),
        FeatureId.ygdk: const FeatureSnapshot(
          feature: FeatureId.ygdk,
          status: FeatureLoadStatus.failure,
          error: UiError(
            code: UbaaErrorCode.networkError,
            title: '网络异常',
            message: '打卡失败',
          ),
        ),
      },
      todos: [
        HomeTodo(
          id: 'bykc:1',
          feature: FeatureId.bykc,
          title: '待选博雅',
          subtitle: '',
          statusLabel: '待选',
          timeLabel: '今天',
          sortTime: now,
        ),
        HomeTodo(
          id: 'ygdk:1',
          feature: FeatureId.ygdk,
          title: '阳光长跑',
          subtitle: '',
          statusLabel: '待完成',
          timeLabel: '本周',
          sortTime: now,
        ),
      ],
    );
    final fixture = ShellFixture(
      snapshots: homeState.sources,
      homeState: homeState,
      onLoadRecentFeatures: () async => [FeatureId.bykc, FeatureId.ygdk],
      healthCloudRead: (_) async => const HealthCloudPage(
        years: [],
        selectedYear: null,
        report: null,
        route: ConnectionMode.direct,
      ),
    );

    const graduateHangzhou = AccountScope(
      academic: StudentKind.graduate,
      detectedCampus: CampusArea.hangzhou,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: AccountScopeScope(
          controls: const AccountScopeControls(scope: graduateHangzhou),
          child: fixture.build(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('recent-bykc')), findsNothing);
    expect(find.byKey(const ValueKey('recent-ygdk')), findsNothing);
    expect(find.byKey(const ValueKey('recent-schedule')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-classroom')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-grades')), findsOneWidget);
    expect(find.byKey(const ValueKey('recent-exam')), findsOneWidget);
    expect(find.text('待选博雅'), findsNothing);
    expect(find.text('阳光长跑'), findsNothing);
    expect(find.textContaining('阳光打卡'), findsNothing);
    expect(find.textContaining('博雅'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('tab-校园')));
    await tester.pumpAndSettle();
    expect(find.text(FeatureId.bykc.title), findsNothing);
    expect(find.text(FeatureId.ygdk.title), findsNothing);
    expect(find.text('健康云'), findsNothing);
    expect(find.text(FeatureId.libbook.title), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: AccountScopeScope(
          controls: const AccountScopeControls(scope: graduateHangzhou),
          child: Scaffold(
            body: CourseHubLanding(
              snapshot: const CourseHubSnapshot(
                sources: {
                  CourseHubSource.schedule: CourseHubSourceStatus(
                    CourseHubSourceState.ready,
                  ),
                },
              ),
              onOpenFeature: (_) {},
              onOpenCourse: (_) {},
              onOpenAssignments: () {},
              onOpenSources: () {},
              onRefresh: () async {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(FeatureId.bykc.title), findsNothing);
    expect(find.text(FeatureId.evaluation.title), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: AccountScopeScope(
          controls: const AccountScopeControls(scope: graduateHangzhou),
          child: Scaffold(
            body: AgendaView(
              scopeKey: 1,
              route: ConnectionMode.direct,
              term: '2026-2027-1',
              display: AgendaDisplayOptions(now: now),
              onOpenSchool: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final quickBar = find.byKey(const ValueKey('agenda-quick-filters'));
    expect(
      find.descendant(of: quickBar, matching: find.text('博雅')),
      findsNothing,
    );
    expect(
      find.descendant(of: quickBar, matching: find.text('阳光打卡')),
      findsNothing,
    );
    expect(
      find.descendant(of: quickBar, matching: find.text('研讨室')),
      findsNothing,
    );

    await tester.tap(find.byTooltip('筛选日程'));
    await tester.pumpAndSettle();
    expect(find.text('博雅'), findsNothing);
    expect(find.text('阳光打卡'), findsNothing);
    expect(find.text('研讨室'), findsNothing);
  });
}
