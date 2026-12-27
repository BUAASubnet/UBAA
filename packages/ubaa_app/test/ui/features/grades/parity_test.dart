import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/grades/cards.dart';
import 'package:ubaa_app/src/ui/features/grades/page.dart';
import 'package:ubaa_app/ui.dart';

final _searchField = find.byKey(
  const ValueKey<String>('resource-search-field'),
);

Future<ResourceStore> _mountGrades(
  WidgetTester tester,
  ReadResult<GradeData> result, {
  GradesAggregateLoader? loadAllGrades,
  Size size = const Size(800, 900),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final store = ResourceStore();
  addTearDown(store.dispose);
  store.grades.seed(result, updatedAt: DateTime.now(), stale: false);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: Scaffold(
        body: GradesPage(
          store: store,
          cacheEpoch: 0,
          visible: true,
          loadAllGrades: loadAllGrades,
        ),
      ),
    ),
  );
  await tester.pump();
  return store;
}

void main() {
  const issue = UiError(
    code: UbaaErrorCode.networkError,
    title: '网络异常',
    message: '学期更新失败',
  );
  testWidgets('本学期无缓存且读取失败时仍展示研究生成绩总览', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    store.grades.recordFailure(issue);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: GradesPage(
            store: store,
            cacheEpoch: 0,
            visible: true,
            loadAllGrades: (_, _) async => const GradesAggregate(
              graduateStatistics: GradeStatistics(
                gpa: 3,
                averageScore: 82,
                gpaCredits: 2,
                averageCredits: 2,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .statistics
          ?.gpa,
      3,
    );
    expect(find.text('学期更新失败'), findsOneWidget);
  });

  testWidgets('历史学期刷新失败保留同学期课程，统计排除失败学期', (tester) async {
    const current = ReadResult(
      data: GradeData(termCode: 'b', grades: []),
    );
    final pending = Completer<GradesAggregate>();
    const old = ReadResult(
      data: GradeData(
        termCode: 'a',
        grades: [Grade(courseName: '历史课程', score: '92', credit: 2)],
      ),
    );
    GradesAggregate aggregate(UiError? error) => GradesAggregate(
      currentTermCode: 'b',
      terms: [
        GradeTermRead(code: 'a', name: '上学期', result: old, error: error),
        const GradeTermRead(code: 'b', name: '本学期', result: current),
      ],
    );
    await _mountGrades(
      tester,
      current,
      loadAllGrades: (_, publish) {
        publish(aggregate(null));
        return pending.future;
      },
    );
    await tester.pump();
    await tester.tap(find.byTooltip('上一学期'));
    await tester.pump();
    expect(find.text('历史课程'), findsOneWidget);
    pending.complete(aggregate(issue));
    await tester.pumpAndSettle();
    expect(find.text('历史课程'), findsOneWidget);
    expect(find.textContaining('更新失败'), findsOneWidget);
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .overall
          ?.courseCount,
      0,
    );
  });

  testWidgets('研究生展示Core统计且历史学期不冒充当前学期', (tester) async {
    await _mountGrades(
      tester,
      const ReadResult<GradeData>(
        resolvedRoute: ConnectionMode.direct,
        data: GradeData(
          termCode: '20251',
          grades: [Grade(courseName: '合成课程', score: '100', credit: 2)],
          statistics: GradeStatistics(
            gpa: 2.5,
            averageScore: 75,
            gpaCredits: 2,
            averageCredits: 2,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final card = tester.widget<GradeSummaryCard>(find.byType(GradeSummaryCard));
    expect(card.statistics?.gpa, 2.5);
    expect(card.statistics?.weightedAverage, 75);
    expect(card.title, '最近有成绩的学期');
  });

  testWidgets('本地统计渐进返回后刷新中仍显示分数', (tester) async {
    final pending = Completer<GradesAggregate>();
    void Function(GradesAggregate)? publish;
    const data = GradeData(
      termCode: 'a',
      grades: [Grade(courseName: '合成课程', score: '80', credit: 2)],
      undergraduateStatistics: UndergraduateGradeStatistics(
        courseCount: 1,
        totalCredits: 2,
        gpa: 3.25,
        weightedAverage: 80,
        arithmeticAverage: 80,
        participatingCredits: 2,
        gpaPointsSum: 6.5,
        weightedScoreSum: 160,
        arithmeticScoreSum: 80,
        scoredCourseCount: 1,
      ),
    );
    await _mountGrades(
      tester,
      const ReadResult<GradeData>(data: data),
      loadAllGrades: (force, onProgress) {
        publish = onProgress;
        return pending.future;
      },
    );
    await tester.pump();
    publish!(
      GradesAggregate(
        terms: [
          GradeTermRead(
            code: 'a',
            name: '合成学期',
            result: ReadResult<GradeData>(
              data: data,
              evidence: DataEvidence(
                accountId: 'synthetic',
                origin: DataOrigin.persisted,
                fetchedAt: DateTime.utc(2026, 9, 1),
                complete: true,
                savedForOffline: true,
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pump();
    final summary = tester
        .widgetList<GradeSummaryCard>(find.byType(GradeSummaryCard))
        .single;
    expect(summary.overall?.courseCount, 1);
    expect(summary.notice, isNull);
    expect(summary.statistics?.courseCount, 1);
    expect(find.textContaining('加权 80 · 算术 80'), findsOneWidget);
    pending.complete(
      const GradesAggregate(
        terms: [
          GradeTermRead(
            code: 'a',
            name: '合成学期',
            result: ReadResult<GradeData>(data: data),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('成绩沿旧版统计和描边卡，过滤不改变完整学期统计', (tester) async {
    const scored = Grade(
      courseName: '合成已出课程',
      courseCode: 'SAFE-1',
      score: '80',
      credit: 2,
      gradePoint: 'RAW-KEEP',
      courseType: '必修',
      scoreType: '正常',
    );
    const missing = Grade(courseName: '合成待出课程', credit: 1);
    await _mountGrades(
      tester,
      const ReadResult<GradeData>(
        data: GradeData(
          termCode: 'term',
          grades: [scored, missing],
          undergraduateStatistics: UndergraduateGradeStatistics(
            courseCount: 2,
            totalCredits: 3,
            gpa: 3.25,
            weightedAverage: 80,
            arithmeticAverage: 80,
            participatingCredits: 2,
            gpaPointsSum: 6.5,
            weightedScoreSum: 160,
            arithmeticScoreSum: 80,
            scoredCourseCount: 1,
          ),
        ),
      ),
      size: const Size(1200, 1200),
    );
    await tester.pumpAndSettle();
    expect(find.text('本学期'), findsOneWidget);
    expect(find.text('2 门 · 3 学分'), findsOneWidget);
    expect(find.byType(DataTable), findsNothing);
    // 绩点原样紧跟分数显示。
    expect(find.textContaining('80  RAW-KEEP'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('本学期')).dy,
      lessThan(tester.getTopLeft(find.text('合成已出课程')).dy),
    );
    await tester.enterText(_searchField, 'SAFE-1');
    await tester.pumpAndSettle();
    expect(find.text('合成待出课程'), findsNothing);
    expect(find.text('合成已出课程'), findsOneWidget);
    // 只看正文文字；搜索框里用户输入的课程号不算展示。
    expect(
      find.byWidgetPredicate((w) => w is Text && w.data == 'SAFE-1'),
      findsNothing,
    );
    final summary = find.widgetWithText(Card, '本学期');
    expect(
      find.descendant(of: summary, matching: find.text('2 门 · 3 学分')),
      findsOneWidget,
    );
  });

  testWidgets('学期切换与顶栏搜索可切至历史学期并联动更新统计和列表', (tester) async {
    const term1Course = Grade(
      courseName: '第一学期课程',
      courseCode: 'T1-1',
      score: '95',
      credit: 3,
      courseType: '必修',
    );
    const term2Course = Grade(
      courseName: '第二学期课程',
      courseCode: 'T2-1',
      score: '88',
      credit: 2,
      courseType: '选修',
    );
    const data1 = GradeData(termCode: 'term1', grades: [term1Course]);
    const data2 = GradeData(termCode: 'term2', grades: [term2Course]);
    await _mountGrades(
      tester,
      const ReadResult<GradeData>(data: data1),
      size: const Size(1200, 1200),
      loadAllGrades: (_, _) async => const GradesAggregate(
        terms: [
          GradeTermRead(
            code: 'term1',
            name: '2024秋',
            result: ReadResult<GradeData>(data: data1),
          ),
          GradeTermRead(
            code: 'term2',
            name: '2025春',
            result: ReadResult<GradeData>(data: data2),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // 默认在第一学期（本学期）
    expect(find.text('本学期'), findsOneWidget);
    expect(find.text('第一学期课程'), findsOneWidget);
    expect(find.text('第二学期课程'), findsNothing);

    // 点击下一学期按钮 (chevron_right)
    await tester.tap(find.byTooltip('下一学期'));
    await tester.pumpAndSettle();

    // 切换至 2025春
    expect(find.text('2025春'), findsNWidgets(2));
    expect(find.text('第二学期课程'), findsOneWidget);
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .statistics
          ?.totalCredits,
      2,
    );
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .overall
          ?.totalCredits,
      5,
    );
    expect(find.text('第一学期课程'), findsNothing);

    // 点击上一学期回到 2024秋（本学期）
    await tester.tap(find.byTooltip('上一学期'));
    await tester.pumpAndSettle();
    expect(find.text('本学期'), findsOneWidget);
    expect(find.text('第一学期课程'), findsOneWidget);

    // 顶栏搜索测试
    await tester.enterText(_searchField, '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的成绩'), findsOneWidget);
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .statistics
          ?.totalCredits,
      3,
    );
    expect(
      tester
          .widget<GradeSummaryCard>(find.byType(GradeSummaryCard))
          .overall
          ?.totalCredits,
      5,
    );
    expect(find.text('第一学期课程'), findsNothing);
  });
}
