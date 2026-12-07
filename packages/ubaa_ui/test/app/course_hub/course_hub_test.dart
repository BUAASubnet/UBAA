import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_ui/src/common/read_navigator.dart'
    show FeatureReadNavigator;
import 'package:ubaa_ui/src/features/course_hub/entries.dart';
import 'package:ubaa_ui/src/features/course_hub/study_landing.dart';
import 'package:ubaa_ui/src/features/schedule/detail.dart';
import 'package:ubaa_ui/src/shared/layout/page_transition.dart';
import '../../support/home_shell_harness.dart';

void main() {
  const query = FeatureQuery(
    view: FeatureQueryView.spocDetail,
    assignmentId: 'task',
  );
  const task = CourseHubAssignment(
    feature: FeatureId.spoc,
    detail: FeatureDetail(
      title: '合成练习',
      presentation: SpocAssignmentPresentation(
        courseId: 'k',
        courseName: '合成课程',
        assignmentId: 'task',
        status: AssignmentSubmissionStatus.unsubmitted,
        statusText: '未提交',
      ),
      readNavigation: FeatureReadNavigation(
        feature: FeatureId.spoc,
        query: query,
      ),
    ),
  );
  const snapshot = CourseHubSnapshot(
    termCode: 'term',
    courses: [
      CourseHubCourse(
        key: 'code:A',
        name: '合成课程',
        courseCode: 'A',
        credit: null,
        teachers: [],
        slots: [],
        nextClass: null,
        spocCourses: [],
        judgeLinks: [],
        assignments: [task],
        exams: [],
        grades: [],
      ),
    ],
    allAssignments: [task],
  );

  testWidgets('课程中心等待首轮水合且保留已加载的 SPOC 课程', (tester) async {
    Future<void> mount(CourseHubSnapshot hub) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CourseHubLanding(
            snapshot: hub,
            onOpenFeature: (_) {},
            onOpenCourse: (_) {},
            onOpenAssignments: () {},
            onOpenSources: () {},
            onRefresh: () async {},
          ),
        ),
      ),
    );
    await mount(
      const CourseHubSnapshot(
        sources: {
          CourseHubSource.schedule: CourseHubSourceStatus(
            CourseHubSourceState.notLoaded,
          ),
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.notLoaded,
          ),
        },
      ),
    );
    expect(find.textContaining('还没有本学期课程'), findsNothing);
    await mount(
      CourseHubSnapshot(
        courses: snapshot.courses,
        sources: const {
          CourseHubSource.schedule: CourseHubSourceStatus(
            CourseHubSourceState.loading,
          ),
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
        },
      ),
    );
    expect(find.text('其他课程（1）'), findsOneWidget);
  });

  testWidgets('课表弹层只打开同学期同代码的课程', (tester) async {
    String? opened;
    for (final term in ['old', 'term']) {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CourseHubEntries(
              snapshot: snapshot,
              term: term,
              open: (key) => opened = key,
              child: Builder(
                builder: (context) => TextButton(
                  onPressed: () => uiShowScheduleDetails(
                    context,
                    const FeatureDetail(
                      title: '合成排课',
                      presentation: ScheduleCoursePresentation(courseCode: 'A'),
                    ),
                  ),
                  child: const Text('排课详情'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('排课详情'));
      await tester.pumpAndSettle();
      if (term == 'old') {
        expect(find.text('进入课程'), findsNothing);
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(find.text('进入课程'));
        expect(opened, 'code:A');
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('从课程主页返回后学习列表恢复到原滚动位置', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hub = ValueNotifier(
      CourseHubSnapshot(
        termCode: 'term',
        courses: [
          for (var index = 0; index < 24; index++)
            CourseHubCourse(
              key: 'course-$index',
              name: '合成课程 $index',
              courseCode: null,
              credit: null,
              teachers: const [],
              slots: const [],
              nextClass: null,
              spocCourses: const [],
              judgeLinks: const [],
              assignments: const [],
              exams: const [],
              grades: const [],
            ),
        ],
      ),
    );
    addTearDown(hub.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: ShellFixture(
          initialDestination: UiDestination.study,
          courseHub: hub,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
      of: find.byType(CourseHubLanding),
      matching: find.byType(Scrollable),
    );
    await tester.tap(find.text('其他课程（24）'));
    await tester.pumpAndSettle();
    final course = find.byKey(const ValueKey('course-hub-course-course-17'));
    await tester.scrollUntilVisible(course, 300, scrollable: scrollable);
    await tester.pumpAndSettle();
    final before = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(before, greaterThan(0));
    await tester.tap(course.hitTestable());
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    expect(scrollable, findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(scrollable).position.pixels,
      closeTo(before, 0.1),
    );
    expect(course.hitTestable(), findsOneWidget);
  });
  testWidgets('课程中心及按来源浏览的功能入口与校园页互不重复', (tester) async {
    await _mountCourseHub(tester, width: 402, snapshot: snapshot);

    final studyRoot = find.byKey(const PageStorageKey('course-hub-landing'));
    final study = await _observedFeatures(
      tester,
      studyRoot,
      shortTitles: const {
        FeatureId.schedule: '课表',
        FeatureId.exam: '考试',
        FeatureId.grades: '成绩',
      },
    );
    final sources = find.byKey(const ValueKey('course-hub-open-sources'));
    final studyScroll = find.descendant(
      of: studyRoot,
      matching: find.byType(Scrollable),
    );
    tester.state<ScrollableState>(studyScroll).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(sources, 220, scrollable: studyScroll);
    await tester.tap(sources);
    await tester.pumpAndSettle();
    study.addAll(
      await _observedFeatures(
        tester,
        find.byKey(const ValueKey('course-hub-sources')),
      ),
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(
      find.widgetWithText(NavigationDestination, UiDestination.campus.label),
    );
    await tester.pumpAndSettle();
    final campus = await _observedFeatures(
      tester,
      find.byType(CustomScrollView),
    );
    expect(study.intersection(campus), isEmpty);
    expect(study, unorderedEquals(UiDestination.study.features));
    expect(
      campus,
      unorderedEquals([
        for (final feature in UiDestination.campus.features)
          if (featureAudience(feature).matches(AccountScope.initial)) feature,
      ]),
    );
  });

  for (final width in [402.0, 1100.0]) {
    testWidgets('课程、全部作业和来源导航 $width', (tester) async {
      final queries = <FeatureQuery>[];
      var needs = 0;
      await _mountCourseHub(
        tester,
        width: width,
        snapshot: snapshot,
        onNeedCourseHub: () => needs++,
        onFeatureQuery: (_, value) async {
          queries.add(value);
        },
      );
      Future<void> tap(String label) async {
        final item = find.text(label).hitTestable().last;
        await tester.tap(item);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> back() async {
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
      }

      expect(needs, 1);
      await tester.tap(find.byKey(const ValueKey('course-hub-quick-schedule')));
      await tester.pump();
      expect(needs, 1);
      await back();
      await tap('其他课程（1）');
      for (final label in ['合成课程', '作业']) {
        await tap(label);
        await tap('合成练习');
        expect(queries.last, query);
        if (width > 600 && label == '合成课程') {
          await tester.tap(find.byTooltip('返回').hitTestable().first);
          await tester.pumpAndSettle();
        } else {
          await back();
        }
        expect(find.text('合成练习').hitTestable(), findsOneWidget);
        await back();
      }
      await tap('按来源浏览');
      await tap(FeatureId.signin.title);
      expect(
        find.widgetWithText(AppBar, FeatureId.signin.title),
        findsOneWidget,
      );
    });
  }

  testWidgets('学习页按来源浏览与全部作业的三层转场保留下层页面与状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const secondTask = CourseHubAssignment(
      feature: FeatureId.spoc,
      detail: FeatureDetail(
        title: '第二门作业',
        presentation: SpocAssignmentPresentation(
          courseId: 'k2',
          courseName: '第二课程',
          assignmentId: 'task-2',
          status: AssignmentSubmissionStatus.unsubmitted,
          statusText: '未提交',
        ),
        readNavigation: FeatureReadNavigation(
          feature: FeatureId.spoc,
          query: FeatureQuery(
            view: FeatureQueryView.spocDetail,
            assignmentId: 'task-2',
          ),
        ),
      ),
    );
    const multiSnapshot = CourseHubSnapshot(
      termCode: 'term',
      courses: [
        CourseHubCourse(
          key: 'code:A',
          name: '合成课程',
          courseCode: 'A',
          credit: null,
          teachers: [],
          slots: [],
          nextClass: null,
          spocCourses: [],
          judgeLinks: [],
          assignments: [task],
          exams: [],
          grades: [],
        ),
        CourseHubCourse(
          key: 'code:B',
          name: '第二课程',
          courseCode: 'B',
          credit: null,
          teachers: [],
          slots: [],
          nextClass: null,
          spocCourses: [],
          judgeLinks: [],
          assignments: [secondTask],
          exams: [],
          grades: [],
        ),
      ],
      allAssignments: [task, secondTask],
    );
    final hub = ValueNotifier(multiSnapshot);
    addTearDown(hub.dispose);
    var revision = 1;
    var signinSnap = const FeatureSnapshot(
      feature: FeatureId.signin,
      status: FeatureLoadStatus.success,
    );
    var spocSnap = const FeatureSnapshot(
      feature: FeatureId.spoc,
      status: FeatureLoadStatus.success,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light().copyWith(platform: TargetPlatform.iOS),
        home: StatefulBuilder(
          builder: (context, setState) => ShellFixture(
            initialDestination: UiDestination.study,
            courseHub: hub,
            snapshots: {
              for (final feature in FeatureId.values)
                feature: switch (feature) {
                  FeatureId.signin => signinSnap,
                  FeatureId.spoc => spocSnap,
                  _ => FeatureSnapshot(feature: feature),
                },
            },
            onFeatureQuery: (feature, q) async {
              setState(() {
                revision++;
                final next = FeatureSnapshot(
                  feature: feature,
                  status: FeatureLoadStatus.success,
                  readContext: FeatureReadContext(
                    query: q,
                    requestRevision: revision,
                  ),
                );
                if (feature == FeatureId.signin) {
                  signinSnap = next;
                } else if (feature == FeatureId.spoc) {
                  spocSnap = next;
                }
              });
            },
          ).build(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 学习页 -> 按来源浏览 -> 每日课程 -> 返回按来源浏览
    final sourcesEntry = find.byKey(const ValueKey('course-hub-open-sources'));
    final studyScroll = find.descendant(
      of: find.byKey(const PageStorageKey('course-hub-landing')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(sourcesEntry, 220, scrollable: studyScroll);
    await tester.tap(sourcesEntry);
    await tester.pumpAndSettle();

    final sourcesView = find.byKey(const ValueKey('course-hub-sources'));
    expect(sourcesView, findsOneWidget);
    await tester.tap(find.text(FeatureId.signin.title));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // L2 滑入途中：按来源浏览仍在树上并向左视差，学习页已被 Offstage，功能页从右侧滑入。
    expect(sourcesView, findsOneWidget);
    expect(tester.getCenter(sourcesView).dx, lessThan(201));
    expect(
      find.byKey(const PageStorageKey('course-hub-landing')),
      findsNothing,
    );
    final signinTitle = find.widgetWithText(AppBar, FeatureId.signin.title);
    expect(tester.getTopLeft(signinTitle).dx, greaterThan(10));

    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    // 返回途中：每日课程向右滑出，按来源浏览从左侧归位（不得从右侧滑入）。
    expect(tester.getTopLeft(signinTitle).dx, greaterThan(10));
    expect(tester.getCenter(sourcesView).dx, lessThanOrEqualTo(201));

    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 2. 全部作业筛选状态在进入作业详情并返回后保留
    tester.state<ScrollableState>(studyScroll).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('course-hub-quick-assignments')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '合成课程'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '合成课程'))
          .selected,
      isTrue,
    );

    await tester.tap(find.text('合成练习'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, '合成课程'))
          .selected,
      isTrue,
      reason: '从作业详情返回全部作业时应保留课程筛选状态',
    );
  });

  testWidgets('功能页深度切换同步外层侧滑，切功能重入不反向滑入', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hub = ValueNotifier(snapshot);
    addTearDown(hub.dispose);
    var spocSnap = FeatureSnapshot(
      feature: FeatureId.spoc,
      status: FeatureLoadStatus.success,
      details: const [
        FeatureDetail(
          title: '合成练习',
          presentation: SpocAssignmentPresentation(
            courseId: 'k',
            courseName: '合成课程',
            assignmentId: 'task',
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未提交',
          ),
          readNavigation: FeatureReadNavigation(
            feature: FeatureId.spoc,
            query: query,
          ),
        ),
      ],
    );
    var signinSnap = const FeatureSnapshot(
      feature: FeatureId.signin,
      status: FeatureLoadStatus.success,
    );
    var revision = 1;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light().copyWith(platform: TargetPlatform.iOS),
        home: StatefulBuilder(
          builder: (context, setState) => ShellFixture(
            initialDestination: UiDestination.study,
            courseHub: hub,
            snapshots: {
              for (final feature in FeatureId.values)
                feature: switch (feature) {
                  FeatureId.spoc => spocSnap,
                  FeatureId.signin => signinSnap,
                  _ => FeatureSnapshot(feature: feature),
                },
            },
            onFeatureQuery: (feature, q) async {
              setState(() {
                revision++;
                if (feature == FeatureId.spoc) {
                  spocSnap = FeatureSnapshot(
                    feature: FeatureId.spoc,
                    status: FeatureLoadStatus.success,
                    readContext: FeatureReadContext(
                      query: q,
                      requestRevision: revision,
                    ),
                    details: spocSnap.details,
                  );
                } else if (feature == FeatureId.signin) {
                  signinSnap = FeatureSnapshot(
                    feature: FeatureId.signin,
                    status: FeatureLoadStatus.success,
                    readContext: FeatureReadContext(
                      query: q,
                      requestRevision: revision,
                    ),
                  );
                }
              });
            },
          ).build(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sourcesEntry = find.byKey(const ValueKey('course-hub-open-sources'));
    final studyScroll = find.descendant(
      of: find.byKey(const PageStorageKey('course-hub-landing')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(sourcesEntry, 220, scrollable: studyScroll);
    await tester.tap(sourcesEntry);
    await tester.pumpAndSettle();

    await tester.tap(find.text(FeatureId.spoc.title));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('edge-back-layer')), findsOneWidget);

    // 进入深度 2：外层 edge-back-layer 应撤除，仅由内层 UiPageTransition 处理返回。
    await tester.tap(find.text('合成练习'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('edge-back-layer')),
      findsNothing,
      reason: '功能页深度 2 时外层边缘返回层必须同步停用',
    );

    // 点返回回深度 1：外层 edge-back-layer 必须恢复。
    await tester.tap(find.byTooltip('返回').hitTestable().first);
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('edge-back-layer')),
      findsOneWidget,
      reason: '退回功能页深度 1 后外层边缘返回层应恢复',
    );

    // 留在深度 2 退出再重入另一个功能，检查内层不触发横向错位过渡。
    await tester.tap(find.text('合成练习'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回').hitTestable().first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回').hitTestable().first);
    await tester.pumpAndSettle();

    await tester.tap(find.text(FeatureId.signin.title));
    await tester.pump(const Duration(milliseconds: 40));
    final fade = tester.widget<FadeTransition>(
      find
          .descendant(
            of: find.byType(UiPageTransition),
            matching: find.byType(FadeTransition),
          )
          .last,
    );
    expect(fade.opacity.value, 1.0, reason: '打开另一功能时内层不应额外叠加淡入或反向滑动');
  });
}

Future<void> _mountCourseHub(
  WidgetTester tester, {
  required double width,
  required CourseHubSnapshot snapshot,
  VoidCallback? onNeedCourseHub,
  Future<void> Function(FeatureId, FeatureQuery)? onFeatureQuery,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 874);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final hub = ValueNotifier(snapshot);
  addTearDown(hub.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: ShellFixture(
        initialDestination: UiDestination.study,
        courseHub: hub,
        onNeedCourseHub: onNeedCourseHub,
        snapshots: {
          for (final feature in FeatureId.values)
            feature: FeatureSnapshot(feature: feature),
        },
        onFeatureQuery: onFeatureQuery,
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
}

Future<Set<FeatureId>> _observedFeatures(
  WidgetTester tester,
  Finder view, {
  Map<FeatureId, String> shortTitles = const {},
}) async {
  final entries = <String, FeatureId>{};
  final scrollable = find.descendant(
    of: view,
    matching: find.byType(Scrollable),
  );
  Finder entry(String label) =>
      find.descendant(of: view, matching: find.text(label));
  final position = tester.state<ScrollableState>(scrollable).position;
  while (true) {
    for (final feature in FeatureId.values) {
      for (final label in [feature.title, ?shortTitles[feature]]) {
        if (entry(label).evaluate().isNotEmpty) entries[label] = feature;
      }
    }
    if (position.pixels >= position.maxScrollExtent) break;
    position.jumpTo(
      (position.pixels + 220).clamp(0.0, position.maxScrollExtent).toDouble(),
    );
    await tester.pumpAndSettle();
  }

  final opened = <FeatureId>{};
  for (final MapEntry(key: label, value: expected) in entries.entries) {
    tester.state<ScrollableState>(scrollable).position.jumpTo(0);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(entry(label), 220, scrollable: scrollable);
    await tester.tap(entry(label));
    // 合成快照停在初始加载状态，只推进进入过渡需要的帧。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final navigator = tester.widget<FeatureReadNavigator>(
      find.byType(FeatureReadNavigator),
    );
    final feature = navigator.snapshot.feature;
    expect(feature, expected, reason: '点击 $label 后打开的领域');
    opened.add(feature);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }
  return opened;
}
