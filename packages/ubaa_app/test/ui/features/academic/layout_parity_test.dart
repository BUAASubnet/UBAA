import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/exam/page.dart';
import 'package:ubaa_app/ui.dart';

final _searchField = find.byKey(
  const ValueKey<String>('resource-search-field'),
);

Future<ResourceStore> _mountExam(
  WidgetTester tester,
  ReadResult<ExamArrangement> result, {
  bool stale = false,
}) async {
  final store = ResourceStore();
  addTearDown(store.dispose);
  store.exams.seed(
    result,
    updatedAt: result.evidence?.fetchedAt ?? clock.now(),
    stale: stale,
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: Scaffold(body: ExamPage(store: store, cacheEpoch: 0)),
    ),
  );
  await tester.pump();
  return store;
}

void main() {
  testWidgets('后台恢复中仍显示已保存考试内容和原时间', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 30)), () async {
      await _mountExam(
        tester,
        ReadResult<ExamArrangement>(
          data: const ExamArrangement(
            arranged: [Exam(courseName: '已保存考试', examDate: '2026-12-01')],
            notArranged: [],
          ),
          evidence: DataEvidence(
            accountId: 'synthetic',
            origin: DataOrigin.persisted,
            fetchedAt: DateTime(2026, 9, 1),
            complete: true,
            savedForOffline: true,
          ),
        ),
        stale: true,
      );
      expect(find.text('已保存考试'), findsWidgets);
    });
  });

  testWidgets('考试跨本地20条分组，结束默认收起且未来先于待定', (tester) async {
    await _mountExam(
      tester,
      ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: [
            for (var i = 0; i < 24; i++)
              Exam(courseName: '已结束$i', examDate: '2020-01-01'),
            const Exam(courseName: '日期异常', examDate: '教务待确认', startTime: '午后'),
            const Exam(courseName: '较晚考试', examDate: '2999-10-02'),
            const Exam(
              courseName: '较早考试',
              examDate: '2999-10-01',
              examSeatNo: 'A018',
              startTime: '09:00',
            ),
          ],
          notArranged: const [Exam(courseName: '未安排课程')],
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已结束考试 (24)'), findsOneWidget);
    expect(find.text('已结束0'), findsNothing);
    expect(find.byType(DataTable), findsNothing);
    expect(find.text('座位 A018'), findsOneWidget);
    expect(find.text('09:00 开始'), findsOneWidget);
    expect(find.text('未安排'), findsOneWidget);
    expect(find.text('时间待定'), findsWidgets);
    expect(
      tester.getTopLeft(find.text('较早考试')).dy,
      lessThan(tester.getTopLeft(find.text('较晚考试')).dy),
    );
    expect(
      tester.getTopLeft(find.text('较晚考试')).dy,
      lessThan(tester.getTopLeft(find.text('日期异常')).dy),
    );
    expect(
      tester.getTopLeft(find.text('已结束考试 (24)')).dy,
      greaterThan(tester.getTopLeft(find.text('日期异常')).dy),
    );
    await tester.ensureVisible(find.text('已结束考试 (24)'));
    await tester.tap(find.text('已结束考试 (24)'));
    await tester.pumpAndSettle();
    expect(find.text('已结束0'), findsOneWidget);
    await tester.ensureVisible(find.text('日期异常'));
    await tester.tap(find.text('日期异常'));
    await tester.pumpAndSettle();
    expect(find.text('教务待确认 · 午后 开始'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('考试低频typed任务编号也可从顶栏筛选，收起后不丢条件', (tester) async {
    await _mountExam(
      tester,
      const ReadResult<ExamArrangement>(
        data: ExamArrangement(
          arranged: [
            Exam(
              courseName: '目标考试',
              taskId: 'TASK-ONLY',
              examDate: '2999-01-01',
            ),
            Exam(courseName: '其他考试', examDate: '2999-01-01'),
          ],
          notArranged: [],
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_searchField, 'TASK-ONLY');
    await tester.pumpAndSettle();
    expect(find.text('目标考试'), findsOneWidget);
    expect(find.text('其他考试'), findsNothing);
  });
}
