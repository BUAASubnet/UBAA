import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/profile.dart';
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
      onLoadRecentFeatures: () async => [FeatureId.cgyy],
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
}
