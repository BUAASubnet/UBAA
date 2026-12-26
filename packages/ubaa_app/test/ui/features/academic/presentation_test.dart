import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/classroom/content.dart';
import 'package:ubaa_app/ui.dart';
import '../../support/home_shell_harness.dart';

void main() {
  testWidgets('不同领域的展示模型仍可通过通用详情读取原字段', (tester) async {
    await _show(tester, FeatureId.schedule, const [
      FeatureDetail(
        title: '保留的详情',
        fields: [FeatureField(label: '原字段', value: '原值')],
        presentation: SpocAssignmentPresentation(
          courseId: 'c1',
          courseName: '课程',
          assignmentId: 'a1',
          status: AssignmentSubmissionStatus.unsubmitted,
          statusText: '未提交',
        ),
      ),
    ]);
    expect(find.text('原值'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('周课表使用周几节次并保留时间待确认课程', (tester) async {
    await _show(tester, FeatureId.schedule, const [
      FeatureDetail(
        title: '程序设计',
        presentation: ScheduleCoursePresentation(
          courseCode: 'CS-1',
          dayOfWeek: 2,
          beginSection: 3,
          endSection: 4,
          beginTime: '10:00',
          endTime: '11:40',
          place: '合成教学楼A203',
        ),
      ),
      FeatureDetail(
        title: '时间字段异常的课程',
        presentation: ScheduleCoursePresentation(
          courseCode: 'CS-2',
          dayOfWeek: 9,
          beginSection: 4,
          endSection: 2,
        ),
      ),
    ]);
    expect(find.text('周二'), findsOneWidget);
    await tester.tap(find.text('程序设计'));
    await tester.pumpAndSettle();
    expect(find.text('星期二 · 第3–4节 · 10:00–11:40'), findsOneWidget);
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();
    final scroll = find.descendant(
      of: find.byKey(const ValueKey('schedule-grid-scroll')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('时间字段异常的课程'),
      400,
      scrollable: scroll,
    );
    expect(find.text('时间待定'), findsOneWidget);
    await tester.ensureVisible(find.text('时间字段异常的课程'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('时间字段异常的课程'));
    await tester.pumpAndSettle();
    expect(find.text('第4–2节'), findsOneWidget);
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空教室明确显示楼层与完整节次令牌', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: Scaffold(
            body: ClassroomContent(
              campus: 1,
              date: DateTime(2026, 9, 9),
              data: const BridgeClassroomQuery(
                code: 0,
                message: '',
                floors: [
                  BridgeClassroomFloor(
                    name: '三层',
                    rooms: [
                      ClassroomInfo(
                        id: 'room-3',
                        floorId: 'F03',
                        name: 'A203',
                        availableSections: '3,13',
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('classroom-table-scroll')),
          matching: find.text('三层'),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('第3节空闲'), findsOneWidget);
      expect(find.bySemanticsLabel('第13节空闲'), findsOneWidget);
      expect(find.bySemanticsLabel('第2节未列为空闲'), findsOneWidget);
      await tester.tap(find.text('A203'));
      await tester.pumpAndSettle();
      expect(find.text('3,13'), findsOneWidget);
      expect(find.text('room-3'), findsNothing);
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}

Future<void> _show(
  WidgetTester tester,
  FeatureId feature,
  List<FeatureDetail> details, {
  double width = 390,
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ShellFixture(
        initialDestination: UiDestination.forFeature(feature),
        user: const UserSummary(username: 'fixture-student'),
        snapshots: {
          for (final id in FeatureId.values)
            id: FeatureSnapshot(
              feature: id,
              status: FeatureLoadStatus.success,
              details: id == feature ? details : const [],
            ),
        },
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  final grid = find.byType(CustomScrollView);
  final card = find.descendant(
    of: grid,
    matching: find.widgetWithText(Card, feature.title),
  );
  await tester.scrollUntilVisible(
    card,
    200,
    scrollable: find.descendant(of: grid, matching: find.byType(Scrollable)),
  );
  await tester.tap(card);
  await tester.pumpAndSettle();
}
