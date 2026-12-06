import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/home/todo_card.dart';

void main() {
  final now = DateTime(2026, 12, 3, 22);

  Future<void> pumpCard(
    WidgetTester tester,
    HomeTodo item, {
    DateTime? current,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeTodoCard(item: item, now: current ?? now, onTap: () {}),
        ),
      ),
    );
  }

  HomeTodo examTodo({
    required String timeLabel,
    required DateTime sortTime,
    DateTime? startsAt,
    DateTime? endsAt,
    String statusLabel = '待考试',
  }) => HomeTodo(
    id: 'exam:1',
    feature: FeatureId.exam,
    title: '高等数学',
    subtitle: '沙河主楼 201 · 座位 8',
    statusLabel: statusLabel,
    timeLabel: timeLabel,
    sortTime: sortTime,
    timeWindow: (start: startsAt, end: endsAt),
  );

  group('HomeTodoCard 考试倒计时展示', () {
    testWidgets('已知开考时间距今多天时显示“还有 X 天”', (tester) async {
      final start = DateTime(2026, 12, 10, 8);
      await pumpCard(
        tester,
        examTodo(
          timeLabel: '12月10日 08:00–10:00',
          sortTime: start,
          startsAt: start,
          endsAt: DateTime(2026, 12, 10, 10),
        ),
      );
      expect(
        find.text('12月10日 08:00–10:00 · 还有 6 天', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('已知开考时间距今数小时时显示“还有 X 小时”', (tester) async {
      final start = DateTime(2026, 12, 4, 8);
      await pumpCard(
        tester,
        examTodo(
          timeLabel: '明天 08:00–10:00',
          sortTime: start,
          startsAt: start,
          endsAt: DateTime(2026, 12, 4, 10),
        ),
      );
      expect(
        find.text('明天 08:00–10:00 · 还有 10 小时', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('已知开考时间不足 1 小时时显示“不到 1 小时”', (tester) async {
      final start = DateTime(2026, 12, 3, 22, 30);
      await pumpCard(
        tester,
        examTodo(
          timeLabel: '今天 22:30–23:30',
          sortTime: start,
          startsAt: start,
          endsAt: DateTime(2026, 12, 3, 23, 30),
        ),
      );
      expect(
        find.text('今天 22:30–23:30 · 不到 1 小时', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('已到或已过开考时间（考试中）不显示倒计时后缀', (tester) async {
      final exactStart = now;
      await pumpCard(
        tester,
        examTodo(
          timeLabel: '今天 22:00–23:30',
          sortTime: exactStart,
          startsAt: exactStart,
          endsAt: DateTime(2026, 12, 3, 23, 30),
          statusLabel: '考试中',
        ),
      );
      expect(find.text('今天 22:00–23:30', findRichText: true), findsOneWidget);
      expect(find.textContaining('还有', findRichText: true), findsNothing);
      expect(find.textContaining('不到 1 小时', findRichText: true), findsNothing);

      final pastStart = DateTime(2026, 12, 3, 21);
      await pumpCard(
        tester,
        examTodo(
          timeLabel: '今天 21:00–23:30',
          sortTime: pastStart,
          startsAt: pastStart,
          endsAt: DateTime(2026, 12, 3, 23, 30),
          statusLabel: '考试中',
        ),
      );
      expect(find.text('今天 21:00–23:30', findRichText: true), findsOneWidget);
      expect(find.textContaining('还有', findRichText: true), findsNothing);
      expect(find.textContaining('不到 1 小时', findRichText: true), findsNothing);
    });

    testWidgets('时间待定但日期在未来时按日历天差显示“还有 X 天”，不显示小时', (tester) async {
      await pumpCard(
        tester,
        examTodo(timeLabel: '12月4日 · 时间待定', sortTime: DateTime(2026, 12, 4)),
      );
      expect(
        find.text('12月4日 · 时间待定 · 还有 1 天', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('小时', findRichText: true), findsNothing);

      await pumpCard(
        tester,
        examTodo(timeLabel: '12月10日 · 时间待定', sortTime: DateTime(2026, 12, 10)),
      );
      expect(
        find.text('12月10日 · 时间待定 · 还有 7 天', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('时间待定且为当天时不显示倒计时后缀', (tester) async {
      await pumpCard(
        tester,
        examTodo(timeLabel: '12月3日 · 时间待定', sortTime: DateTime(2026, 12, 3)),
        current: DateTime(2026, 12, 3, 10),
      );
      expect(find.text('12月3日 · 时间待定', findRichText: true), findsOneWidget);
      expect(find.textContaining('还有', findRichText: true), findsNothing);
      expect(find.textContaining('不到 1 小时', findRichText: true), findsNothing);
    });
  });

  group('其他待办类型剩余时间逻辑', () {
    testWidgets('有截止时间的待办保持天/小时/不到 1 小时显示并在过期后隐藏', (tester) async {
      HomeTodo spocTodo(DateTime deadline) => HomeTodo(
        id: 'spoc:1',
        feature: FeatureId.spoc,
        title: '课程作业',
        subtitle: '离散数学',
        statusLabel: '待提交',
        timeLabel: '截止时间',
        sortTime: deadline,
        deadline: deadline,
      );

      await pumpCard(tester, spocTodo(DateTime(2026, 12, 5, 22)));
      expect(find.text('截止时间 · 还有 2 天', findRichText: true), findsOneWidget);

      await pumpCard(tester, spocTodo(DateTime(2026, 12, 4, 1)));
      expect(find.text('截止时间 · 还有 3 小时', findRichText: true), findsOneWidget);

      await pumpCard(tester, spocTodo(DateTime(2026, 12, 3, 22, 15)));
      expect(find.text('截止时间 · 不到 1 小时', findRichText: true), findsOneWidget);

      await pumpCard(tester, spocTodo(now));
      expect(find.text('截止时间', findRichText: true), findsOneWidget);
      expect(find.textContaining('还有', findRichText: true), findsNothing);
      expect(find.textContaining('不到 1 小时', findRichText: true), findsNothing);
    });

    testWidgets('非考试的无截止时间时段待办不显示倒计时后缀', (tester) async {
      final start = DateTime(2026, 12, 5, 19);
      await pumpCard(
        tester,
        HomeTodo(
          id: 'bykc:1',
          feature: FeatureId.bykc,
          title: '博雅讲座',
          subtitle: '报告厅',
          statusLabel: '即将开始',
          timeLabel: '12月5日 19:00–21:00',
          sortTime: start,
          timeWindow: (start: start, end: DateTime(2026, 12, 5, 21)),
        ),
      );
      expect(
        find.text('12月5日 19:00–21:00', findRichText: true),
        findsOneWidget,
      );
      expect(find.textContaining('还有', findRichText: true), findsNothing);
    });

    testWidgets('自建待办显示「待办」且无重复状态标签，自建日程显示「日程」', (tester) async {
      await pumpCard(
        tester,
        HomeTodo(
          id: 'local:task:undated',
          feature: FeatureId.schedule,
          title: '整理复习笔记',
          subtitle: '高等数学',
          statusLabel: '待办',
          timeLabel: '无日期',
          sortTime: DateTime.utc(9999),
          local: true,
          localKind: AgendaKind.task,
        ),
      );
      expect(find.text('待办'), findsOneWidget);
      expect(find.text('高等数学'), findsOneWidget);
      expect(find.text('无日期', findRichText: true), findsOneWidget);

      final start = DateTime(2026, 12, 5, 14);
      await pumpCard(
        tester,
        HomeTodo(
          id: 'local:event:1',
          feature: FeatureId.schedule,
          title: '组会',
          subtitle: '',
          statusLabel: '',
          timeLabel: '12月5日 14:00–15:00',
          sortTime: start,
          timeWindow: (start: start, end: DateTime(2026, 12, 5, 15)),
          local: true,
          localKind: AgendaKind.event,
        ),
      );
      expect(find.text('日程'), findsOneWidget);
      expect(find.text('我的日程'), findsNothing);
    });
  });
}
