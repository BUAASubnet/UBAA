import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/classroom/content.dart';
import 'package:ubaa_app/src/ui/features/schedule/content.dart';
import 'package:ubaa_app/ui.dart';

void main() {
  testWidgets('周课表使用周几节次并保留时间待确认课程', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1000);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: const Scaffold(
          body: ScheduleContent(
            courses: [
              CourseClass(
                courseCode: 'CS-1',
                courseName: '程序设计',
                dayOfWeek: 2,
                beginSection: 3,
                endSection: 4,
                beginTime: '10:00',
                endTime: '11:40',
                placeName: '合成教学楼A203',
              ),
              CourseClass(
                courseCode: 'CS-2',
                courseName: '时间字段异常的课程',
                dayOfWeek: 9,
                beginSection: 4,
                endSection: 2,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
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
