import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/week_content.dart';
import 'package:ubaa_app/src/ui/shared/layout/seven_day_grid.dart';
import '../flow_test.dart' show app, opened;
import 'view_modes_test.dart' show at, course, reveal;
import '../support.dart';

void main() {
  testWidgets('列表翻周保留范围内其他日期的事项，选日只移动起点，左右滑动切换周次', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final backend = MemoryAgenda();
      final service = await opened(backend);
      await service.create(
        AgendaDraft(
          content: AgendaContent(
            kind: AgendaKind.task,
            title: '十三日待办',
            allDay: false,
            due: at(13, 18),
          ),
          exdates: [],
        ),
        at(1, 9),
      );
      await tester.pumpWidget(app(service));
      await tester.pumpAndSettle();
      expect(find.text('十三日待办'), findsOneWidget);
      await tester.tap(find.byTooltip('下一周'));
      await tester.pumpAndSettle();
      expect(find.text('十三日待办'), findsOneWidget);
      await tester.tap(find.byTooltip('上一周'));
      await tester.pumpAndSettle();
      expect(find.text('十三日待办'), findsOneWidget);
      // 列表点选日期只移动起点，不收成单日，也不需要“显示全部日期”。
      await tester.tap(find.bySemanticsLabel('周四 11月5日'));
      await tester.pumpAndSettle();
      expect(find.text('十三日待办'), findsOneWidget);
      expect(find.text('显示全部日期'), findsNothing);
      // 左右滑动切换周次，而不是切换底栏页面。
      final before = find.bySemanticsLabel('周四 11月5日');
      await tester.fling(
        find.byKey(const ValueKey('agenda-swipe')),
        const Offset(-300, 0),
        1000,
      );
      await tester.pumpAndSettle();
      expect(before, findsNothing);
      expect(find.bySemanticsLabel('周四 11月12日'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('周视图顶部的全天事项也显示课程冲突', (tester) async {
    final backend = MemoryAgenda()..school.add(course());
    final service = await opened(backend);
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.event,
          title: '全天避课安排',
          allDay: true,
          start: at(5, 0),
          end: at(6, 0),
        ),
        exdates: [],
      ),
      at(1, 9),
    );
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    await reveal(tester, find.textContaining('全天避课安排'));
    expect(
      tester
          .widget<Tooltip>(
            find.ancestor(
              of: find.textContaining('全天避课安排'),
              matching: find.byType(Tooltip),
            ),
          )
          .message,
      contains('与课程重叠'),
    );
  });

  testWidgets('全天行每天直接显示两项，其余收成 +N 并可打开', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    for (final (title, hour) in [('第一项', 18), ('第二项', 20), ('第三项', 22)])
      await service.create(
        AgendaDraft(
          content: AgendaContent(
            kind: AgendaKind.task,
            title: title,
            allDay: false,
            due: at(5, hour),
          ),
          exdates: [],
        ),
        at(1, 9),
      );
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    expect(find.textContaining('第三项'), findsNothing);
    await tester.tap(find.text('+1'));
    await tester.pumpAndSettle();
    expect(find.text('第三项'), findsOneWidget);
    expect(find.text('第一项'), findsOneWidget);
  });

  testWidgets('超出默认时间的日程向前后扩展网格', (tester) async {
    final service = await opened(MemoryAgenda());
    for (final (start, end) in [(6, 7), (23, 24)]) {
      await service.create(
        AgendaDraft(
          content: AgendaContent(
            kind: AgendaKind.event,
            title: '边界日程$start',
            allDay: false,
            start: at(5, start),
            end: at(end == 24 ? 6 : 5, end % 24),
          ),
          exdates: [],
        ),
        at(1, 9),
      );
    }
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    expect(find.text('06:00'), findsOneWidget);
    expect(find.text('23:00'), findsOneWidget);
    expect(
      tester.widget<SevenDayTimeGrid>(find.byType(SevenDayTimeGrid)).rows,
      18,
    );
  });

  testWidgets('重叠时段并排可分别打开，跨午夜沿同一发生身份分列，截止项位于顶部', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    Future<AgendaItem> create(String title, int first, int last) =>
        service.create(
          AgendaDraft(
            content: AgendaContent(
              kind: AgendaKind.event,
              title: title,
              allDay: false,
              start: at(5, first),
              end: at(5, last),
            ),
            exdates: [],
          ),
          at(1, 9),
        );
    final first = await create('第一个时段', 9, 11);
    final second = await create('第二个时段', 10, 12);
    final overnight = await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.event,
          title: '跨午夜安排',
          allDay: false,
          start: at(5, 23),
          end: at(6, 1),
        ),
        exdates: [],
      ),
      at(1, 9),
    );
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '周五截止',
          allDay: false,
          due: at(6, 18),
        ),
        exdates: [],
      ),
      at(1, 9),
    );
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    await reveal(tester, find.byKey(const ValueKey('agenda-week-grid')));
    Finder slot(AgendaItem item, int day) => find.byKey(
      ValueKey(
        'agenda-week-local:${item.id}:${item.content.start!.rfc3339}-$day',
      ),
    );
    final a = tester.getRect(slot(first, 3)),
        b = tester.getRect(slot(second, 3));
    expect(a.right, lessThanOrEqualTo(b.left), reason: '时间重叠时不能互相遮挡');
    expect(find.textContaining('周五截止'), findsOneWidget);
    expect(
      tester.getTopLeft(find.textContaining('周五截止')).dy,
      lessThan(
        tester.getTopLeft(find.byKey(const ValueKey('agenda-week-grid'))).dy,
      ),
    );
    expect(slot(overnight, 3), findsOneWidget);
    expect(slot(overnight, 4), findsOneWidget);
    await tester.tapAt(a.center);
    await tester.pumpAndSettle();
    expect(find.text('编辑事项'), findsOneWidget);
    // 模态面板只留拖动条，点面板外关闭。
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    await tester.tapAt(b.center);
    await tester.pumpAndSettle();
    expect(find.text('第二个时段'), findsWidgets);
    expect(find.text('编辑事项'), findsOneWidget);
  });

  testWidgets('窄屏周视图七列完整可见且无需横向滚动，每天均可点选', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final selected = <DateTime>[];
    final semantics = tester.ensureSemantics();
    try {
      for (final width in [320.0, 402.0]) {
        tester.view.physicalSize = Size(width, 874);
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: AgendaWeekContent(
                  date: DateTime.utc(2026, 11, 5),
                  entries: const [],
                  allEntries: const [],
                  onOpen: (_) {},
                  onDate: selected.add,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final bounds = tester.getRect(find.byType(AgendaWeekContent));
        for (var index = 0; index < 7; index++) {
          final day = DateTime.utc(2026, 11, 2 + index);
          final header = find.bySemanticsLabel(
            '周${['一', '二', '三', '四', '五', '六', '日'][index]} 11月${day.day}日',
          );
          final rect = tester.getRect(header);
          expect(rect.left, greaterThanOrEqualTo(bounds.left));
          expect(rect.right, lessThanOrEqualTo(bounds.right + .001));
          expect(rect.width, closeTo((bounds.width - 40) / 7, .001));
          await tester.tap(header);
          expect(selected.last, day);
        }
        for (final scrollable in tester.stateList<ScrollableState>(
          find.descendant(
            of: find.byType(AgendaWeekContent),
            matching: find.byType(Scrollable),
          ),
        )) {
          if (scrollable.position.axis == Axis.horizontal) {
            expect(scrollable.position.maxScrollExtent, 0);
          }
        }
        expect(tester.takeException(), isNull);
      }
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('周视图首帧即按最早事项定位滚动偏移，换周与首次填充事项均无帧间猛跳', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(402, 500);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    AgendaEntry localPeriod(String id, String startRfc, String endRfc) {
      final timing = AgendaTiming(
        kind: AgendaTimingKind.period,
        start: AgendaTime(rfc3339: startRfc, timezone: 'Asia/Shanghai'),
        end: AgendaTime(rfc3339: endRfc, timezone: 'Asia/Shanghai'),
      );
      return AgendaEntry(
        local: AgendaOccurrence(
          itemId: id,
          recurrenceId: startRfc,
          overridden: false,
          content: AgendaContent(
            kind: AgendaKind.event,
            title: '事项$id',
            allDay: false,
            start: timing.start,
            end: timing.end,
          ),
        ),
        timing: timing,
        sortTime: timing.start,
        soon: false,
        completed: false,
        hidden: false,
      );
    }

    ScrollPosition verticalPosition() => tester
        .stateList<ScrollableState>(
          find.descendant(
            of: find.byKey(const ValueKey('agenda-week-grid')),
            matching: find.byType(Scrollable),
          ),
        )
        .firstWhere((s) => s.position.axis == Axis.vertical)
        .position;

    Widget buildWeek({
      required DateTime date,
      required List<AgendaEntry> entries,
    }) => MaterialApp(
      home: Scaffold(
        body: AgendaWeekContent(
          date: date,
          entries: entries,
          allEntries: entries,
          onOpen: (_) {},
          onDate: (_) {},
        ),
      ),
    );

    // 1. 首帧既有跨午夜事项（将 firstHour 拉到 00:00）又有 10:00 日间事项：首帧直接定位，不等下一帧 jumpTo。
    final week1Entries = [
      localPeriod(
        'overnight',
        '2026-11-05T23:00:00+08:00',
        '2026-11-06T01:00:00+08:00',
      ),
      localPeriod(
        'morning',
        '2026-11-05T10:00:00+08:00',
        '2026-11-05T11:00:00+08:00',
      ),
    ];
    await tester.pumpWidget(
      buildWeek(date: DateTime.utc(2026, 11, 5), entries: week1Entries),
    );
    final firstFramePixels = verticalPosition().pixels;
    expect(
      firstFramePixels,
      closeTo((10.0 - 0.25) * 56.0, 0.01),
      reason: '首帧就应停在最早日间事项上方一刻钟，不能先画 00:00 再在下一帧猛跳',
    );
    await tester.pumpAndSettle();
    expect(verticalPosition().pixels, closeTo(firstFramePixels, 0.01));

    // 2. 换到下一周（最早事项在 14:00，firstHour=8）：换周首帧直接定位到新偏移。
    final week2Entries = [
      localPeriod(
        'afternoon',
        '2026-11-12T14:00:00+08:00',
        '2026-11-12T15:30:00+08:00',
      ),
    ];
    await tester.pumpWidget(
      buildWeek(date: DateTime.utc(2026, 11, 12), entries: week2Entries),
    );
    final week2FirstFrame = verticalPosition().pixels;
    expect(week2FirstFrame, closeTo((6.0 - 0.25) * 56.0, 0.01));
    await tester.pumpAndSettle();
    expect(verticalPosition().pixels, closeTo(week2FirstFrame, 0.01));

    // 3. 空列表首次挂载后再填充事项且用户尚未滚动：填充当帧立即定位。
    await tester.pumpWidget(
      buildWeek(date: DateTime.utc(2026, 11, 19), entries: const []),
    );
    expect(verticalPosition().pixels, 0);
    final week3Entries = [
      localPeriod(
        'late',
        '2026-11-19T13:00:00+08:00',
        '2026-11-19T14:00:00+08:00',
      ),
    ];
    await tester.pumpWidget(
      buildWeek(date: DateTime.utc(2026, 11, 19), entries: week3Entries),
    );
    expect(verticalPosition().pixels, closeTo((5.0 - 0.25) * 56.0, 0.01));

    // 4. 晚间事项（18:00）在大视口下初始偏移不得超过 maxScrollExtent，首帧即贴底无越界回弹。
    tester.view.physicalSize = const Size(402, 650);
    final week4Entries = [
      localPeriod(
        'evening',
        '2026-11-26T18:00:00+08:00',
        '2026-11-26T20:00:00+08:00',
      ),
    ];
    await tester.pumpWidget(
      buildWeek(date: DateTime.utc(2026, 11, 26), entries: week4Entries),
    );
    final eveningPos = verticalPosition();
    final eveningFirstFrame = eveningPos.pixels;
    expect(eveningFirstFrame, lessThanOrEqualTo(eveningPos.maxScrollExtent));
    expect(eveningFirstFrame, closeTo(eveningPos.maxScrollExtent, 0.01));
    await tester.pumpAndSettle();
    expect(verticalPosition().pixels, closeTo(eveningFirstFrame, 0.01));

    // 视口宽度变化与销毁不应抛出旧 ScrollController 异常。
    tester.view.physicalSize = const Size(820, 500);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });
}
