import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore, SpocDetailKey;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/src/ui/features/course_hub/entries.dart';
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
          snapshots: resolvedHomeSnapshots(),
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

  testWidgets('首次从日程跨标签打开未挂载的学习课程主页不丢失路由', (tester) async {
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
          initialDestination: UiDestination.agenda,
          courseHub: hub,
          snapshots: resolvedHomeSnapshots(),
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    final entries = CourseHubEntries.of(
      tester.element(find.byType(AgendaView)),
    );
    expect(entries, isNotNull);
    entries!.open('code:A');
    await tester.pumpAndSettle();
    expect(find.byType(CourseHubCoursePage), findsOneWidget);
    expect(find.widgetWithText(AppBar, '合成课程'), findsOneWidget);
  });
}

Future<void> _mountCourseHub(
  WidgetTester tester, {
  required double width,
  required CourseHubSnapshot snapshot,
  ResourceStore? store,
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
        store: store,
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
