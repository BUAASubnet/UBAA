import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore, SpocDetailKey;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/src/ui/features/course_hub/entries.dart';
import 'package:ubaa_app/src/ui/features/course_hub/navigation.dart'
    show CourseHubPage;
import 'package:ubaa_app/src/ui/features/course_hub/study_landing.dart';
import 'package:ubaa_app/src/ui/features/schedule/detail.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../../support/home_shell_harness.dart';

void main() {
  const task = CourseHubAssignment.spoc(
    SpocAssignmentSummary(
      courseId: 'k',
      courseName: '合成课程',
      assignmentId: 'task',
      title: '合成练习',
      submissionStatus: SpocSubmissionStatus.unsubmitted,
      submissionStatusText: '未提交',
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
                    const CourseClass(courseCode: 'A', courseName: '合成排课'),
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
  for (final width in [402.0, 1100.0]) {
    testWidgets('课程、全部作业和来源导航 $width', (tester) async {
      final fetchedDetails = <String>[];
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async {
          if (key is SpocDetailKey) {
            fetchedDetails.add(key.assignmentId);
            return ReadResult<SpocAssignmentDetail>(
              resolvedRoute: ConnectionMode.direct,
              data: SpocAssignmentDetail(
                assignmentId: key.assignmentId,
                courseId: 'k',
                courseName: '合成课程',
                title: '合成练习',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
                submitModes: const <String>[],
                allowedExtensions: const <String>[],
                isGroupAssignment: false,
              ),
            );
          }
          return null;
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      var needs = 0;
      await _mountCourseHub(
        tester,
        width: width,
        snapshot: snapshot,
        store: store,
        onNeedCourseHub: () => needs++,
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
        expect(fetchedDetails.last, 'task');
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

  testWidgets('从作业详情返回全部作业时保留课程筛选状态', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const secondTask = CourseHubAssignment.spoc(
      SpocAssignmentSummary(
        courseId: 'k2',
        courseName: '第二课程',
        assignmentId: 'task-2',
        title: '第二门作业',
        submissionStatus: SpocSubmissionStatus.unsubmitted,
        submissionStatusText: '未提交',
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
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light().copyWith(platform: TargetPlatform.iOS),
        home: ShellFixture(
          store: store,
          initialDestination: UiDestination.study,
          courseHub: hub,
        ).build(),
      ),
    );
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

  testWidgets('从日程原地打开课程主页并返回日程，课程中心可见性回调准确', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hub = ValueNotifier(snapshot);
    addTearDown(hub.dispose);
    var enters = 0, leaves = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.agenda,
          courseHub: hub,
          onNeedCourseHub: () => enters++,
          onLeaveCourseHub: () => leaves++,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    expect(enters, 0);
    expect(leaves, 0);

    final entries = CourseHubEntries.of(
      tester.element(find.byType(AgendaView)),
    );
    expect(entries, isNotNull);
    entries!.open('code:A');
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    expect(find.widgetWithText(AppBar, '合成课程'), findsOneWidget);
    expect(enters, 1);
    expect(leaves, 0);

    // 点返回应直接回到日程标签页，不切换至学习标签页。
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsNothing);
    expect(find.byType(AgendaView).hitTestable(), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.agenda.index,
    );
    expect(leaves, 1);
  });

  testWidgets('学习页进入课程主页不误触发离开回调，进入作业详情后离开、返回再恢复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hub = ValueNotifier(snapshot);
    addTearDown(hub.dispose);
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    var enters = 0, leaves = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          store: store,
          initialDestination: UiDestination.study,
          courseHub: hub,
          onNeedCourseHub: () => enters++,
          onLeaveCourseHub: () => leaves++,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    expect(enters, 1);
    expect(leaves, 0);

    await tester.tap(find.text('其他课程（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成课程'));
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    expect(enters, 1);
    expect(leaves, 0);

    // 从课程主页进入作业详情（非 CourseHubRouteInfo），触发离开回调。
    await tester.tap(find.text('合成练习'));
    await tester.pumpAndSettle();
    expect(leaves, 1);

    // 返回课程主页时重新触发进入回调，再返回学习根页保持活跃不误离开。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    expect(enters, 2);
    expect(leaves, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubLanding), findsOneWidget);
    expect(leaves, 1);
  });

  testWidgets('助手打开全部作业、按来源浏览和课程主页均切到学习标签，返回回到学习根页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 874);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final hub = ValueNotifier(snapshot);
    addTearDown(hub.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.home,
          courseHub: hub,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    final shellState = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );

    shellState.assistantDevice()!.destination('assignments')!.open();
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubAssignmentsPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.study.index,
    );

    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.campus.index),
    );
    await tester.pumpAndSettle();
    shellState.assistantDevice()!.destination('sources')!.open();
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubSourcesPage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.study.index,
    );

    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.home.index),
    );
    await tester.pumpAndSettle();
    shellState.assistantDevice()!.openCourseHub(CourseHubPage.course, 'code:A');
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.study.index,
    );
  });

  testWidgets('学习页来源警告在单/多来源失败时提供内联错误详情入口', (tester) async {
    const spocError = UiError(
      code: UbaaErrorCode.timeout,
      title: 'SPOC 课程超时',
      message: '请求超时，请重试',
      issueId: 'UBAA-hub-spoc-1',
    );
    const judgeError = UiError(
      code: UbaaErrorCode.upstreamUnavailable,
      title: '希冀作业不可用',
      message: '希冀服务暂不可用',
      issueId: 'UBAA-hub-judge-2',
    );

    // 单个来源失败：点“错误详情”直接打开该问题的详情面板
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          child: Scaffold(
            body: CourseHubLanding(
              snapshot: const CourseHubSnapshot(
                sources: {
                  CourseHubSource.spocCourses: CourseHubSourceStatus(
                    CourseHubSourceState.failed,
                    spocError,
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
    final warning = find.byKey(const ValueKey('course-hub-source-warning'));
    expect(
      find.descendant(of: warning, matching: find.byTooltip('错误详情')),
      findsOneWidget,
    );
    await tester.tap(
      find.descendant(of: warning, matching: find.byTooltip('错误详情')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();
    expect(find.text('错误编号：UBAA-hub-spoc-1'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // 多个来源失败：点“错误详情”打开来源状态汇总面板，可分别点进各来源错误详情
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          child: Scaffold(
            body: CourseHubLanding(
              snapshot: const CourseHubSnapshot(
                sources: {
                  CourseHubSource.spocCourses: CourseHubSourceStatus(
                    CourseHubSourceState.failed,
                    spocError,
                  ),
                  CourseHubSource.judgeAssignments: CourseHubSourceStatus(
                    CourseHubSourceState.failed,
                    judgeError,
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
    await tester.tap(
      find.descendant(of: warning, matching: find.byTooltip('错误详情')),
    );
    await tester.pumpAndSettle();
    expect(find.text('学习来源加载状态'), findsOneWidget);
    expect(find.text('SPOC 课程：SPOC 课程超时'), findsOneWidget);
    expect(find.text('希冀作业：希冀作业不可用'), findsOneWidget);
    await tester.tap(find.text('错误详情').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();
    expect(find.text('错误编号：UBAA-hub-judge-2'), findsOneWidget);
  });

  testWidgets('打开课程主页后 courseHub 变为 null 不抛出空断言崩溃且可安全返回', (tester) async {
    final hub = ValueNotifier<CourseHubSnapshot>(snapshot);
    addTearDown(hub.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.study,
          courseHub: hub,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('其他课程（1）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成课程'));
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);

    // 模拟宿主重建时 courseHub 置空，路由重建不得抛出 _TypeError
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          initialDestination: UiDestination.study,
          courseHub: null,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('课程数据暂不可用'), findsOneWidget);

    // 仍可安全返回学习根页
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('课程数据暂不可用'), findsNothing);
  });
}

Future<void> _mountCourseHub(
  WidgetTester tester, {
  required double width,
  required CourseHubSnapshot snapshot,
  ResourceStore? store,
  VoidCallback? onNeedCourseHub,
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
        store: store,
        initialDestination: UiDestination.study,
        courseHub: hub,
        onNeedCourseHub: onNeedCourseHub,
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
}
