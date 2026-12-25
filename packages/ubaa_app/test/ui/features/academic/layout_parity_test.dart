import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import '../assignments/content_test.dart' show showFeature;
import 'package:ubaa_test_support/navigation.dart';

void main() {
  testWidgets('后台恢复中仍显示已保存考试内容和原时间', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 30)), () async {
      await showFeature(
        tester,
        FeatureId.exam,
        const [
          FeatureDetail(
            title: '已保存考试',
            presentation: ExamPresentation(arranged: true, date: '2026-12-01'),
          ),
        ],
        [],
        status: FeatureLoadStatus.loading,
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 1),
          complete: true,
          savedForOffline: true,
        ),
      );
      expect(find.text('已保存考试'), findsWidgets);
    });
  });

  testWidgets('考试跨本地20条分组，结束默认收起且未来先于待定', (tester) async {
    final queries = <FeatureQuery>[];
    await showFeature(tester, FeatureId.exam, [
      for (var i = 0; i < 24; i++)
        FeatureDetail(
          title: '已结束$i',
          presentation: const ExamPresentation(
            arranged: true,
            date: '2020-01-01',
          ),
        ),
      const FeatureDetail(
        title: '日期异常',
        presentation: ExamPresentation(
          arranged: true,
          date: '教务待确认',
          startTime: '午后',
        ),
      ),
      const FeatureDetail(
        title: '较晚考试',
        presentation: ExamPresentation(arranged: true, date: '2999-10-02'),
      ),
      const FeatureDetail(
        title: '较早考试',
        presentation: ExamPresentation(
          arranged: true,
          date: '2999-10-01',
          seat: 'A018',
          startTime: '09:00',
        ),
      ),
      const FeatureDetail(
        title: '未安排课程',
        presentation: ExamPresentation(arranged: false),
      ),
    ], queries);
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
    await openQueryPanel(tester);
    await closeQueryPanel(tester);
    expect(find.text('已结束0'), findsOneWidget);
    expect(queries, isEmpty);
    await tester.ensureVisible(find.text('日期异常'));
    await tester.tap(find.text('日期异常'));
    await tester.pumpAndSettle();
    expect(find.text('教务待确认 · 午后 开始'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  testWidgets('考试低频typed任务编号也可从顶栏筛选，收起后不丢条件', (tester) async {
    final queries = <FeatureQuery>[];
    await showFeature(tester, FeatureId.exam, const [
      FeatureDetail(
        title: '目标考试',
        presentation: ExamPresentation(
          arranged: true,
          taskId: 'TASK-ONLY',
          date: '2999-01-01',
        ),
      ),
      FeatureDetail(
        title: '其他考试',
        presentation: ExamPresentation(arranged: true, date: '2999-01-01'),
      ),
    ], queries);
    await openQueryPanel(tester);
    await tester.enterText(searchField, 'TASK-ONLY');
    await closeQueryPanel(tester);
    expect(find.text('目标考试'), findsOneWidget);
    expect(find.text('其他考试'), findsNothing);
    expect(queries, isEmpty);
  });
}
