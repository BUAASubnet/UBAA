import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/cache_status.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/ui.dart' show UbaaTheme;
import '../flow_test.dart' show opened;
import '../support.dart';

class _DynamicExamAgenda extends MemoryAgenda {
  int queryCount = 0;

  @override
  Future<AgendaQueryResult> query(AgendaQuery q) async {
    queryCount++;
    final current = DateTime.parse(q.now.rfc3339);
    final start = DateTime.parse('2026-12-26T13:20:00+08:00');
    final end = DateTime.parse('2026-12-26T15:20:00+08:00');
    final timing = AgendaTiming(
      kind: AgendaTimingKind.period,
      start: AgendaTime(
        rfc3339: '2026-12-26T13:20:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
      end: AgendaTime(
        rfc3339: '2026-12-26T15:20:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    );
    final label = current.isAfter(end)
        ? '已结束'
        : !current.isBefore(start)
        ? '考试中'
        : '待考试';
    return AgendaQueryResult(
      entries: [
        AgendaEntry(
          school: SchoolAgendaItem(
            key: SchoolAgendaKey(source: 'exam', upstreamId: 'exam-1'),
            timing: timing,
            title: '自动控制原理A (1)',
            subtitle: '学院路校区/主楼主201',
            location: '学院路校区/主楼主201',
            statusLabel: label,
            upstreamStatus: AgendaUpstreamStatus(
              feature: AgendaFeature.exam,
              completed: false,
            ),
            navigation: AgendaNavigation(
              feature: AgendaFeature.exam,
              term: '2026-2027-1',
              date: '2026-12-26',
            ),
            homeTodo: !current.isAfter(end),
          ),
          timing: timing,
          sortTime: timing.start,
          soon: false,
          completed: false,
          hidden: false,
        ),
      ],
      sources: const [],
    );
  }
}

AgendaObservation _observation({
  required int verified,
  required int attempt,
  bool succeeded = true,
}) => AgendaObservation(
  scope: AgendaCacheScope(
    route: ConnectionMode.direct,
    kind: AgendaCacheKind.exams,
  ),
  fetchedAt: verified,
  lastVerifiedAt: verified,
  lastAttemptAt: attempt,
  lastAttemptSucceeded: succeeded,
  completeness: AgendaCompleteness.complete,
);

void main() {
  final now = DateTime.utc(2026, 11, 5, 15);
  final nowSeconds =
      DateTime.parse(agendaTime(now).rfc3339).millisecondsSinceEpoch ~/ 1000;
  final status = AgendaCacheStatus(sources: [], now: agendaTime(now));

  test('内容未变化的成功确认与取得新内容都显示为更新时间', () {
    final reused = _observation(
      verified: nowSeconds - 1800,
      attempt: nowSeconds - 60,
    );
    expect(status.freshness([reused]), '1 分钟前更新');
    final fresh = _observation(
      verified: nowSeconds - 120,
      attempt: nowSeconds - 120,
    );
    expect(status.freshness([fresh]), '2 分钟前更新');
  });

  test('失败的尝试不能当作更新完成', () {
    final failed = _observation(
      verified: nowSeconds - 1800,
      attempt: nowSeconds - 60,
      succeeded: false,
    );
    expect(status.freshness([failed]), '30 分钟前更新');
  });

  testWidgets('考试跨过结束时间后，日程页在定时刷新与重新可见时更新为已结束', (tester) async {
    final backend = _DynamicExamAgenda();
    final service = await opened(backend);
    // 北京时间 15:19 -> UTC 07:19
    var instant = DateTime.utc(2026, 12, 26, 7, 19);
    Widget buildView({bool visible = true}) => MaterialApp(
      theme: UbaaTheme.light(),
      localizationsDelegates: UbaaTheme.localizationsDelegates,
      supportedLocales: UbaaTheme.supportedLocales,
      home: Scaffold(
        body: AgendaView(
          service: service,
          scopeKey: 'synthetic',
          route: ConnectionMode.direct,
          term: '2026-2027-1',
          onOpenSchool: (_) {},
          display: AgendaDisplayOptions(
            visible: visible,
            agendaClock: Clock(() => instant),
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildView());
    await tester.pumpAndSettle();
    expect(find.text('考试中'), findsOneWidget);
    expect(find.text('已结束'), findsNothing);
    expect(backend.queryCount, 1);

    // 切走再切回且未跨边界时不重复查询。
    await tester.pumpWidget(buildView(visible: false));
    await tester.pumpWidget(buildView(visible: true));
    await tester.pumpAndSettle();
    expect(backend.queryCount, 1);

    // 跨过结束时刻 15:20 到 15:21（UTC 07:21），定时刷新更新为已结束。
    instant = DateTime.utc(2026, 12, 26, 7, 21);
    await tester.pump(const Duration(minutes: 1));
    await tester.pumpAndSettle();
    expect(find.text('已结束'), findsOneWidget);
    expect(find.text('考试中'), findsNothing);
    expect(backend.queryCount, 2);

    // 隐藏状态下从 13:19 跨到 13:20（待考试 -> 考试中），重新可见时刷新。
    instant = DateTime.utc(2026, 12, 26, 5, 19);
    await tester.pumpWidget(buildView(visible: false));
    await tester.pumpWidget(buildView(visible: true));
    await tester.pumpAndSettle();
    expect(find.text('待考试'), findsOneWidget);
    final beforeHidden = backend.queryCount;
    await tester.pumpWidget(buildView(visible: false));
    instant = DateTime.utc(2026, 12, 26, 5, 20);
    await tester.pumpWidget(buildView(visible: true));
    await tester.pumpAndSettle();
    expect(find.text('考试中'), findsOneWidget);
    expect(backend.queryCount, beforeHidden + 1);
  });
}
