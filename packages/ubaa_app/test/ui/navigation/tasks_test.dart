import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/features/signin/page.dart' show SigninFilter;
import 'package:ubaa_app/src/ui/shared/feature_catalog.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

const _featureExpectations =
    <FeatureId, (IconData, UiDestination, String?, bool)>{
      FeatureId.schedule: (
        Icons.calendar_today,
        UiDestination.study,
        null,
        false,
      ),
      FeatureId.exam: (
        Icons.assignment_outlined,
        UiDestination.study,
        '搜索考试',
        true,
      ),
      FeatureId.grades: (Icons.grade, UiDestination.study, '搜索成绩', true),
      FeatureId.bykc: (Icons.school, UiDestination.study, '搜索博雅课程', true),
      FeatureId.classroom: (
        Icons.meeting_room,
        UiDestination.campus,
        '搜索教室或楼栋',
        false,
      ),
      FeatureId.spoc: (
        Icons.assignment_turned_in,
        UiDestination.study,
        '搜索 SPOC 作业',
        true,
      ),
      FeatureId.judge: (Icons.code, UiDestination.study, '搜索希冀作业', true),
      FeatureId.libbook: (Icons.event_seat, UiDestination.campus, null, false),
      FeatureId.signin: (Icons.how_to_reg, UiDestination.study, '搜索课程', true),
      FeatureId.cgyy: (
        Icons.groups_outlined,
        UiDestination.campus,
        null,
        false,
      ),
      FeatureId.hangzhouCgyy: (
        Icons.stadium_outlined,
        UiDestination.campus,
        null,
        false,
      ),
      FeatureId.ygdk: (Icons.wb_sunny, UiDestination.campus, '搜索打卡记录', false),
      FeatureId.evaluation: (
        Icons.rate_review_outlined,
        UiDestination.study,
        '搜索课程或教师',
        true,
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

  testWidgets('十三个领域沿展示分组进入且不新增查询', (tester) async {
    var currentScope = initialAccountScope;
    await _mount(tester, accountScope: currentScope);
    expect(find.widgetWithText(AppBar, '首页'), findsOneWidget);
    for (final feature in FeatureId.values) {
      final (icon, group, hint, filter) = _featureExpectations[feature]!;
      expect(uiFeatureIcon(feature), icon, reason: feature.name);
      expect(UiDestination.forFeature(feature), group, reason: feature.name);
      if (!featureAudience(feature).matches(currentScope)) {
        currentScope = feature == FeatureId.hangzhouCgyy
            ? const AccountScope(campusPreference: CampusPreference.hangzhou)
            : initialAccountScope;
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
      final detail = switch (feature) {
        FeatureId.exam => '保留课程 1',
        FeatureId.ygdk => '本学期认定次数 0 次',
        _ => '合成详情-${feature.wireName}',
      };
      expect(find.text(detail), findsOneWidget, reason: feature.name);
      _expectToolbar(feature, hint, filter);
      if (feature == FeatureId.evaluation) {
        await tester.enterText(searchField, '已评');
        await tester.pumpAndSettle();
        expect(find.text(detail), findsNothing);
        await tester.enterText(searchField, '待评');
        await tester.pumpAndSettle();
        expect(find.text(detail), findsOneWidget);
        FocusManager.instance.primaryFocus?.unfocus();
      }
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
      UiDestination.about,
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
        if (label == '我的' ||
            (width < 600 && (label == '设置' || label == '关于'))) {
          await openUtility(tester, label);
          expect(find.widgetWithText(AppBar, label), findsOneWidget);
          if (width < 600 && (label == '设置' || label == '关于')) {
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
        expect(rail.labelType, NavigationRailLabelType.all);
      } else {
        expect(find.widgetWithText(ListTile, '校园'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    }
  });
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
  if (feature == FeatureId.signin) {
    final segments = find.byType(SegmentedButton<SigninFilter>);
    expect(
      find.descendant(of: segments, matching: find.text('未签到')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: segments, matching: find.text('已签到')),
      findsOneWidget,
    );
  } else if (feature == FeatureId.evaluation) {
    expect(find.textContaining('待评 1'), findsWidgets);
    expect(find.textContaining('已评'), findsWidgets);
  } else {
    expect(
      find.byKey(const ValueKey<String>('resource-filter-button')),
      filter ? findsOneWidget : findsNothing,
      reason: feature.name,
    );
  }
  expect(
    find.byTooltip('选择学期'),
    feature == FeatureId.schedule ? findsOneWidget : findsNothing,
    reason: feature.name,
  );
}

Future<void> _mount(
  WidgetTester tester, {
  AccountScope accountScope = initialAccountScope,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(599, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = FakeBridgeSessionClient();
  final store = fixtureStore(client);
  final now = DateTime.now();
  String label(FeatureId id) => '合成详情-${id.wireName}';
  seedSchedule(store, fixtureWeek(label(FeatureId.schedule)));
  store.exams.seed(fixtureExams, updatedAt: now);
  store.grades.seed(fixtureGrades([label(FeatureId.grades)]), updatedAt: now);
  store.spocAssignments.seed(
    ReadResult(
      data: SpocAssignments(
        termCode: '20261',
        assignments: [
          SpocAssignmentSummary(
            assignmentId: '1',
            courseId: '1',
            courseName: '课程',
            title: label(FeatureId.spoc),
            submissionStatus: SpocSubmissionStatus.unsubmitted,
            submissionStatusText: '未提交',
          ),
        ],
      ),
    ),
    updatedAt: now,
  );
  store.judgeSummaries.seed(
    ReadResult(
      data: [
        JudgeAssignmentSummary(
          courseId: '2',
          courseName: '课程',
          assignmentId: '2',
          title: label(FeatureId.judge),
          totalProblems: 2,
          submittedCount: 0,
          submissionStatus: JudgeSubmissionStatus.unsubmitted,
          submissionStatusText: '未提交',
        ),
      ],
    ),
    updatedAt: now,
  );
  store.signinToday.seed(
    ReadResult(
      data: [
        SigninClass(
          courseId: '1',
          courseName: label(FeatureId.signin),
          classBeginTime: '08:00',
          classEndTime: '09:00',
          signinEligibility: ActionEligibility.denied,
        ),
      ],
    ),
    updatedAt: now,
  );
  store.evaluation.seed(
    ReadResult(
      data: EvaluationCoursesResponse(
        failedScopes: [],
        courses: [
          EvaluationCourse(
            id: '1',
            kcmc: label(FeatureId.evaluation),
            bpmc: '学院',
            isEvaluated: false,
            submitEligibility: ActionEligibility.denied,
          ),
        ],
        progress: const EvaluationProgress(
          totalCourses: 1,
          evaluatedCourses: 0,
          pendingCourses: 1,
        ),
      ),
    ),
    updatedAt: now,
  );
  store.ygdk.seed(
    client.defaultCoreValue(CoreSlotId.ygdk)! as ReadResult<YgdkOverview>,
    updatedAt: now,
  );
  void seed<T>(DynamicResourceKey key, ReadResult<T> result) =>
      store.dynamicSlot<ReadResult<T>>(key).seed(result, updatedAt: now);
  seed(catalogKey, fixtureCatalog(label(FeatureId.bykc)));
  const records = YgdkRecordsKey();
  seed(
    records,
    client.defaultDynamicValue(records)! as ReadResult<YgdkRecordsPage>,
  );
  final day = homeDateKey(homeCampusTime(now));
  seed(
    ClassroomsKey(campus: 1, date: day),
    ReadResult(
      data: BridgeClassroomQuery(
        code: 0,
        message: '',
        floors: [
          BridgeClassroomFloor(
            name: '教学楼',
            rooms: [
              ClassroomInfo(
                id: '1',
                floorId: '1',
                name: label(FeatureId.classroom),
                availableSections: '1,2,3',
              ),
            ],
          ),
        ],
      ),
    ),
  );
  seed(
    LibbookAreasKey(premisesId: '1', day: day),
    const ReadResult<List<LibBookArea>>(data: []),
  );
  seed(
    LibbookLibrariesKey(day),
    ReadResult(
      data: [
        LibBookLibrary(
          id: '1',
          name: label(FeatureId.libbook),
          freeNum: 0,
          totalNum: 0,
          storeys: [],
        ),
      ],
    ),
  );
  for (final hz in [false, true]) {
    final name = label(hz ? FeatureId.hangzhouCgyy : FeatureId.cgyy);
    seed(
      CgyySitesKey(hangzhou: hz),
      ReadResult(
        data: [
          CgyyVenueSite(
            id: 1,
            siteName: name,
            venueName: name,
            campusName: '沙河校区',
          ),
        ],
      ),
    );
    final key = CgyyDayKey(siteId: 1, date: day, hangzhou: hz);
    seed(key, client.defaultDynamicValue(key)! as ReadResult<CgyyDayInfo>);
  }
  addTearDown(() {
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: AccountScopeScope(
        controls: AccountScopeControls(scope: accountScope),
        child: ShellFixture(
          user: const UserSummary(username: 'fixture-student'),
          store: store,
          onRefresh: () async => fail('导航不能新增刷新'),
          onRetryFeature: (_) async => fail('导航不能新增重试'),
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}
