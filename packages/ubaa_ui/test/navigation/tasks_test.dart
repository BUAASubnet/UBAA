import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/common/paged_results.dart';
import 'package:ubaa_ui/src/shared/feature_catalog.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/navigation.dart';
import '../support/home_shell_harness.dart';

const _featureExpectations =
    <FeatureId, (IconData, UiDestination, String?, bool, FeatureQueryView?)>{
      FeatureId.schedule: (
        Icons.calendar_today,
        UiDestination.study,
        null,
        false,
        null,
      ),
      FeatureId.exam: (
        Icons.assignment_outlined,
        UiDestination.study,
        '搜索课程或考场',
        true,
        null,
      ),
      FeatureId.grades: (
        Icons.grade,
        UiDestination.study,
        '搜索课程名称',
        true,
        null,
      ),
      FeatureId.bykc: (
        Icons.school,
        UiDestination.study,
        '搜索课程、教师或地点',
        true,
        FeatureQueryView.summary,
      ),
      FeatureId.classroom: (
        Icons.meeting_room,
        UiDestination.campus,
        '搜索教学楼或教室',
        false,
        null,
      ),
      FeatureId.spoc: (
        Icons.assignment_turned_in,
        UiDestination.study,
        '搜索课程名称或作业标题',
        true,
        null,
      ),
      FeatureId.judge: (
        Icons.code,
        UiDestination.study,
        '搜索课程名称或作业标题',
        true,
        null,
      ),
      FeatureId.libbook: (
        Icons.event_seat,
        UiDestination.campus,
        null,
        false,
        FeatureQueryView.libbookBookings,
      ),
      FeatureId.signin: (
        Icons.how_to_reg,
        UiDestination.study,
        '搜索课程',
        true,
        null,
      ),
      FeatureId.cgyy: (
        Icons.groups_outlined,
        UiDestination.campus,
        null,
        false,
        FeatureQueryView.cgyyOrders,
      ),
      FeatureId.hangzhouCgyy: (
        Icons.stadium_outlined,
        UiDestination.campus,
        null,
        false,
        FeatureQueryView.cgyyOrders,
      ),
      FeatureId.ygdk: (
        Icons.wb_sunny,
        UiDestination.campus,
        null,
        false,
        FeatureQueryView.ygdkRecords,
      ),
      FeatureId.evaluation: (
        Icons.rate_review_outlined,
        UiDestination.study,
        '搜索课程或教师',
        true,
        null,
      ),
    };

void main() {
  test('每个功能都有完整的界面登记', () {
    for (final feature in FeatureId.values) {
      expect(
        () => uiFeatureRegistration(feature),
        returnsNormally,
        reason: feature.name,
      );
    }
  });

  testWidgets('十二个领域沿展示分组进入且不新增查询', (tester) async {
    var currentScope = AccountScope.initial;
    await _mount(tester, accountScope: currentScope);
    expect(find.widgetWithText(AppBar, '首页'), findsOneWidget);
    for (final feature in FeatureId.values) {
      final (icon, group, hint, filter, pagedView) =
          _featureExpectations[feature]!;
      expect(uiFeatureIcon(feature), icon, reason: feature.name);
      expect(UiDestination.forFeature(feature), group, reason: feature.name);
      _expectPagination(feature, pagedView);
      if (!featureAudience(feature).matches(currentScope)) {
        currentScope = feature == FeatureId.hangzhouCgyy
            ? const AccountScope(campusPreference: CampusPreference.hangzhou)
            : AccountScope.initial;
        await _mount(tester, accountScope: currentScope);
      }
      await openFeature(tester, feature);
      expect(
        find.widgetWithText(
          AppBar,
          feature == FeatureId.schedule ? '课表' : feature.title,
        ),
        findsOneWidget,
      );
      expect(find.text('合成详情-${feature.wireName}'), findsOneWidget);
      _expectToolbar(feature, hint, filter);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, group.label), findsOneWidget);
      expect(find.byTooltip('返回'), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  test('学习和校园入口保留各自的展示顺序', () {
    expect(UiDestination.study.features, [
      FeatureId.schedule,
      FeatureId.signin,
      FeatureId.spoc,
      FeatureId.judge,
      FeatureId.bykc,
      FeatureId.exam,
      FeatureId.grades,
      FeatureId.evaluation,
    ]);
    expect(UiDestination.campus.features, [
      FeatureId.classroom,
      FeatureId.libbook,
      FeatureId.cgyy,
      FeatureId.hangzhouCgyy,
      FeatureId.ygdk,
    ]);
    for (final destination in [
      UiDestination.home,
      UiDestination.agenda,
      UiDestination.me,
      UiDestination.settings,
    ]) {
      expect(destination.features, isEmpty, reason: destination.name);
    }
  });

  testWidgets('手机横屏高度不足时侧边导航的每个分组仍可点击', (tester) async {
    await _mount(tester);
    tester.view.physicalSize = const Size(874, 402);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    for (final destination in UiDestination.values.take(4)) {
      // 不先滚动：用户看不到被遮住的入口，也不会想到侧边栏可以滚动。
      final target = find.byTooltip(destination.label);
      expect(target.hitTestable(), findsOneWidget, reason: destination.label);
      await tester.tap(target);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<NavigationRail>(find.byType(NavigationRail))
            .selectedIndex,
        destination.index,
        reason: destination.label,
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一导航在599到600到999到1000使用对应形态且标签可读', (tester) async {
    await _mount(tester);
    final state = tester.state(find.byType(UbaaMainShell));
    for (final width in <double>[599, 600, 999, 1000]) {
      tester.view.physicalSize = Size(width, 1000);
      await tester.pumpAndSettle();
      expect(tester.state(find.byType(UbaaMainShell)), same(state));
      for (final label in UiDestination.values.map((item) => item.label)) {
        if (label == '我的' || (width < 600 && label == '设置')) {
          await openUtility(tester, label);
          expect(find.widgetWithText(AppBar, label), findsOneWidget);
          if (width < 600 && label == '设置') {
            expect(find.byType(NavigationBar), findsNothing);
            await tester.tap(find.byTooltip('返回'));
            await tester.pumpAndSettle();
          }
        } else if (width >= 600 && width < 1000) {
          expect(find.byTooltip(label), findsOneWidget);
        } else {
          expect(find.text(label), findsWidgets);
        }
      }
      if (width < 600) {
        expect(find.byType(NavigationBar), findsOneWidget);
        expect(find.byType(NavigationRail), findsNothing);
      } else if (width < 1000) {
        expect(find.byType(NavigationBar), findsNothing);
        expect(find.byType(NavigationRail), findsOneWidget);
        final rail = tester.widget<NavigationRail>(find.byType(NavigationRail));
        expect(rail.extended, isFalse);
        expect(rail.labelType, NavigationRailLabelType.none);
      } else {
        expect(find.widgetWithText(ListTile, '校园'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });
}

void _expectPagination(FeatureId feature, FeatureQueryView? pagedView) {
  expect(
    FeatureQueryView.values.where(
      (view) => PagedResults.supports(feature, FeatureQuery(view: view)),
    ),
    pagedView == null ? isEmpty : [pagedView],
    reason: feature.name,
  );
  expect(
    PagedResults.supports(feature, null),
    pagedView == FeatureQueryView.summary,
    reason: feature.name,
  );
  expect(
    PagedResults.firstPage(feature),
    feature == FeatureId.cgyy || feature == FeatureId.hangzhouCgyy ? 0 : 1,
  );
}

void _expectToolbar(FeatureId feature, String? hint, bool filter) {
  expect(
    searchField,
    hint == null ? findsNothing : findsOneWidget,
    reason: feature.name,
  );
  if (hint != null) {
    expect(find.text(hint), findsOneWidget, reason: feature.name);
  }
  expect(
    find.byKey(const ValueKey<String>('feature-filter-button')),
    filter ? findsOneWidget : findsNothing,
    reason: feature.name,
  );
  expect(
    find.byTooltip('选择学期'),
    feature == FeatureId.schedule ? findsOneWidget : findsNothing,
    reason: feature.name,
  );
}

Future<void> _mount(
  WidgetTester tester, {
  AccountScope accountScope = AccountScope.initial,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(599, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AccountScopeScope(
        controls: AccountScopeControls(scope: accountScope),
        child: ShellFixture(
          user: const UserSummary(username: 'fixture-student'),
          snapshots: <FeatureId, FeatureSnapshot>{
            for (final feature in FeatureId.values)
              feature: FeatureSnapshot(
                feature: feature,
                status: FeatureLoadStatus.success,
                summary: '合成结果',
                details: <FeatureDetail>[
                  FeatureDetail(
                    title: '合成详情-${feature.wireName}',
                    presentation: feature == FeatureId.judge
                        ? JudgeAssignmentPresentation(
                            courseId: 'c',
                            courseName: '合成课程',
                            assignmentId: 'a',
                            status: AssignmentSubmissionStatus.unsubmitted,
                            statusText: '未提交',
                            totalProblems: 1,
                            submittedCount: 0,
                          )
                        : feature == FeatureId.spoc
                        ? const SpocAssignmentPresentation(
                            courseId: 'c',
                            courseName: '合成课程',
                            assignmentId: 'a',
                            status: AssignmentSubmissionStatus.unsubmitted,
                            statusText: '未提交',
                          )
                        : null,
                  ),
                ],
              ),
          },
          onRefresh: () async => fail('导航不能新增刷新'),
          onRetryFeature: (_) async => fail('导航不能新增重试'),
          onFeatureQuery: (_, _) async => fail('导航不能新增业务查询'),
          onCommitWrite: (_) async => fail('功能卡片只能导航，不能提交写入'),
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
