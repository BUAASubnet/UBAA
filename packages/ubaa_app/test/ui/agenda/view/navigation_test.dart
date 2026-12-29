import '../../support/home_shell_harness.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore, SpocDetailKey;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart' show LoadingPlaceholder;
import 'package:clock/clock.dart';
import 'package:ubaa_test_support/home_todos.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../flow_test.dart' show opened;
import '../support.dart';

void main() {
  testWidgets('首页查看全部进入日程待办，末尾学校事项从原详情单层返回', (tester) async {
    tester.view.physicalSize = const Size(500, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final backend = MemoryAgenda();
    final service = await opened(backend);
    final now = AgendaTime(
      rfc3339: '2026-11-05T09:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    for (var i = 0; i < 5; i++) {
      backend.school.add(
        SchoolAgendaItem(
          key: SchoolAgendaKey(source: 'spoc', upstreamId: 'a$i'),
          timing: AgendaTiming(kind: AgendaTimingKind.deadline, due: now),
          title: '任务$i',
          subtitle: '合成课程',
          statusLabel: '未提交',
          upstreamStatus: AgendaUpstreamStatus(
            feature: AgendaFeature.spoc,
            completed: false,
          ),
          navigation: AgendaNavigation(
            feature: AgendaFeature.spoc,
            assignmentId: 'a$i',
          ),
          homeTodo: true,
        ),
      );
    }
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.event,
          title: '本地日程',
          allDay: false,
          start: now,
          end: AgendaTime(
            rfc3339: '2026-11-05T10:00:00+08:00',
            timezone: 'Asia/Shanghai',
          ),
        ),
        exdates: [],
      ),
      now,
    );
    final detailRequests = <String>[];
    final client = FakeBridgeSessionClient(accountId: 'synthetic')
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is SpocDetailKey) {
          detailRequests.add(key.assignmentId);
          return ReadResult<SpocAssignmentDetail>(
            resolvedRoute: ConnectionMode.direct,
            data: SpocAssignmentDetail(
              assignmentId: key.assignmentId,
              courseId: 'c',
              courseName: '合成课程',
              title: '合成作业详情',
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
    store.spocAssignments.seed(
      ReadResult<SpocAssignments>(
        resolvedRoute: ConnectionMode.direct,
        data: SpocAssignments(
          termCode: 'synthetic',
          assignments: [
            for (var i = 0; i < 5; i++)
              SpocAssignmentSummary(
                courseId: 'c',
                courseName: '合成课程',
                assignmentId: 'a$i',
                title: '任务$i',
                dueTime: '2026-11-05 20:00:00',
                submissionStatus: SpocSubmissionStatus.unsubmitted,
                submissionStatusText: '未提交',
              ),
          ],
        ),
      ),
      updatedAt: DateTime(2026, 11, 5, 9),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: HomeShellHarness(
          project: homeTodoFixture,
          fixture: ShellFixture(
            cacheAccountId: 'synthetic',
            store: store,
            agenda: AgendaAccess(service: service, term: 'synthetic'),
            homeClock: Clock.fixed(DateTime(2026, 11, 5, 9)),
            onRefresh: () async => fail('本机导航不刷新学校'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final toggle = find.byKey(const ValueKey('home-todos-toggle'));
    expect(find.text('任务4'), findsNothing);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(find.text('任务4'), findsOneWidget);
    final all = find.byKey(const ValueKey('home-todos-agenda'));
    AgendaViewState agenda() =>
        tester.state<AgendaViewState>(find.byType(AgendaView));
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(
      find
          .descendant(
            of: find.byType(AgendaView),
            matching: find.byKey(const ValueKey('agenda-range-picker')),
          )
          .hitTestable(),
      findsOneWidget,
    );
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.agenda.index,
    );
    expect(agenda().todos, isTrue);
    expect(find.text('任务4').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('筛选日程'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, '仅看待办'));
    await tester.pumpAndSettle();
    expect(agenda().todos, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, '完成'));
    await tester.pumpAndSettle();
    expect(find.text('本地日程').hitTestable(), findsOneWidget);
    await tester.tap(find.widgetWithText(NavigationDestination, '首页'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(all);
    await tester.tap(all);
    await tester.pumpAndSettle();
    expect(agenda().todos, isTrue, reason: '每次首页查看全部都应重新启用待办筛选');
    await tester.ensureVisible(find.text('任务4'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('任务4'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('查看原页面'));
    await tester.pumpAndSettle();
    expect(detailRequests.last, 'a4');
    expect(find.byTooltip('返回'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(
      find
          .descendant(
            of: find.byType(AgendaView),
            matching: find.byKey(const ValueKey('agenda-range-picker')),
          )
          .hitTestable(),
      findsOneWidget,
    );
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.agenda.index,
    );
    expect(agenda().todos, isTrue);
    // 待办只有截止时刻，切到周视图时退回全部，网格才不会空着。
    await tester.tap(find.text('周'));
    await tester.pumpAndSettle();
    expect(agenda().todos, isFalse);
  });

  testWidgets('离屏日程页重新激活且范围变化时不误播横向滑入动画，页内翻周正常播放过渡', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    final time = AgendaTime(
      rfc3339: '2026-11-05T09:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '今日待办事项',
          allDay: false,
          due: time,
        ),
        exdates: const [],
      ),
      time,
    );

    Widget buildAgenda({
      required bool visible,
      int todoRequest = 0,
      DateTime? initialDate,
      int dateRequest = 0,
    }) => MaterialApp(
      theme: UbaaTheme.light(),
      localizationsDelegates: UbaaTheme.localizationsDelegates,
      supportedLocales: UbaaTheme.supportedLocales,
      home: Scaffold(
        body: AgendaView(
          service: service,
          scopeKey: 'synthetic',
          term: '2026-2027-1',
          onOpenSchool: (_) {},
          display: AgendaDisplayOptions(
            visible: visible,
            todoRequest: todoRequest,
            initialDate: initialDate,
            dateRequest: dateRequest,
            now: DateTime.utc(2026, 11, 5, 9),
          ),
        ),
      ),
    );

    await tester.pumpWidget(buildAgenda(visible: true));
    await tester.pumpAndSettle();
    final steadyX = tester.getTopLeft(find.text('今日待办事项')).dx;

    // 模拟切回首页后带新日期进入日程（pageKey 改变，但从 visible=false 激活到 true）。
    await tester.pumpWidget(buildAgenda(visible: false));
    await tester.pump();
    await tester.pumpWidget(
      buildAgenda(
        visible: true,
        initialDate: DateTime.utc(2026, 11, 3),
        dateRequest: 1,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      tester.getTopLeft(find.text('今日待办事项')).dx,
      closeTo(steadyX, 0.01),
      reason: '从其他标签页或小组件激活进入日程时不得播放 28px 横向滑入跳动',
    );
    await tester.pumpAndSettle();

    // 已在日程页内主动翻周时，仍保持横向过渡动画。
    await tester.tap(find.byTooltip('上一周'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      (tester.getTopLeft(find.text('今日待办事项')).dx - steadyX).abs(),
      greaterThan(1.0),
      reason: '页内主动翻周仍应播放平滑过渡',
    );
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('今日待办事项')).dx, closeTo(steadyX, 0.01));
  });

  testWidgets('命中后台预热快照时首次打开日程首帧同步渲染，无空白页和加载条闪烁', (tester) async {
    final backend = _CountingMemoryAgenda();
    final service = await opened(backend);
    final now = DateTime.utc(2026, 11, 5, 9);
    final time = AgendaTime(
      rfc3339: '2026-11-05T14:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '预热好的日程事项',
          allDay: false,
          due: time,
        ),
        exdates: const [],
      ),
      time,
    );
    final day = agendaDay(now);
    final window = agendaDefaultListQueryWindow(day, adjustMidnight: true);
    final preloadedResult = await service.query(
      AgendaQuery(
        route: ConnectionMode.direct,
        term: '2026-2027-1',
        from: agendaDate(window.start),
        to: agendaDate(window.end),
        now: agendaTime(now),
        includeHidden: true,
        ygdkEnabled: true,
        ygdkWeekDone: false,
        ygdkTermDone: false,
      ),
    );
    final snapshot = AgendaPreloadSnapshot(
      accountId: service.accountId!,
      accountGeneration: service.accountGeneration,
      term: '2026-2027-1',
      day: day,
      start: window.start,
      end: window.end,
      ygdkEnabled: true,
      ygdkTermDone: false,
      loadedAt: now,
      result: preloadedResult,
    );
    backend.queryCalls = 0;

    // 1. 直接点底部「日程」：首帧即渲染出日程卡片，不出现 LoadingPlaceholder 且不重复查询。
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        localizationsDelegates: UbaaTheme.localizationsDelegates,
        supportedLocales: UbaaTheme.supportedLocales,
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 'synthetic',
            term: '2026-2027-1',
            onOpenSchool: (_) {},
            display: AgendaDisplayOptions(visible: true, now: now),
            school: AgendaSchoolOptions(takePreloadedSnapshot: () => snapshot),
          ),
        ),
      ),
    );
    expect(find.text('预热好的日程事项'), findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(backend.queryCalls, 0);

    // 2. 首页「去日程」(todoRequest=1, 需要 180 天窗口)：首帧仍立即展示且无加载条，后台静默扩展窗口。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        localizationsDelegates: UbaaTheme.localizationsDelegates,
        supportedLocales: UbaaTheme.supportedLocales,
        home: Scaffold(
          body: AgendaView(
            service: service,
            scopeKey: 'synthetic',
            term: '2026-2027-1',
            onOpenSchool: (_) {},
            display: AgendaDisplayOptions(
              visible: true,
              todoRequest: 1,
              now: now,
            ),
            school: AgendaSchoolOptions(takePreloadedSnapshot: () => snapshot),
          ),
        ),
      ),
    );
    expect(find.text('预热好的日程事项'), findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);
    await tester.pumpAndSettle();
    expect(backend.queryCalls, 1);
  });
}

final class _CountingMemoryAgenda extends MemoryAgenda {
  int queryCalls = 0;

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) {
    queryCalls++;
    return super.query(query);
  }
}
