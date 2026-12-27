import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/grades/cards.dart';

void main() {
  testWidgets('未出分学期保留学分并显示待出提示，出分后恢复统计', (tester) async {
    Future<void> mount(bool scored) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: GradeSummaryCard(
            title: '本学期',
            showCourseAndCredits: true,
            statistics: GradeSummaryMetrics(
              courseCount: 1,
              totalCredits: 3,
              gpa: scored ? 3.81 : null,
              weightedAverage: scored ? 90 : null,
              arithmeticAverage: scored ? 90 : null,
            ),
          ),
        ),
      ),
    );
    await mount(false);
    expect(find.text('1 门 · 3 学分 · 成绩待出'), findsOneWidget);
    expect(find.text('成绩尚未公布'), findsOneWidget);
    await mount(true);
    expect(find.text('1 门 · 3 学分'), findsOneWidget);
    expect(find.text('3.81'), findsOneWidget);
    expect(find.text('90'), findsNWidgets(2));
  });

  for (final (credits, expected) in [
    ([23.5, .1, .1], '23.7'),
    ([.1, .2], '0.3'),
    ([2.0, 1.0], '3'),
    ([.25, .5], '0.75'),
  ]) {
    testWidgets('学分累加后的统计显示 $expected，避免浮点尾数并保留有效小数', (tester) async {
      final statistics = GradeSummaryMetrics(
        courseCount: credits.length,
        totalCredits: credits.reduce((left, right) => left + right),
        weightedAverage: 90,
        arithmeticAverage: 90,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: GradeSummaryCard(
              title: '本学期',
              statistics: statistics,
              showCourseAndCredits: true,
            ),
          ),
        ),
      );
      final total = find.byType(GradeSummaryCard);
      expect(
        find.descendant(
          of: total,
          matching: find.text('${credits.length} 门 · $expected 学分'),
        ),
        findsOneWidget,
      );
    });
  }
}
