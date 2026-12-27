import 'dart:async';

import 'package:clock/clock.dart';

import '../agenda/flow_test.dart' show opened;
import '../agenda/support.dart';
import '../agenda/view/view_modes_test.dart' show at;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show ScheduleWeekKey;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/app/home.dart' show HomeView;
import 'package:ubaa_app/src/ui/features/agenda/view.dart';
import 'package:ubaa_app/src/ui/shared/sync_status.dart' show UiSyncStatus;

import '../support/shell_mount.dart';

void main() {
  testWidgets('键盘动画调整可用高度时不重建主壳和各标签导航栈', (tester) async {
    await mount(tester);
    addTearDown(tester.view.resetViewInsets);
    final previous = debugOnRebuildDirtyWidget;
    var builds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.widget is UbaaMainShell) builds++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    final before = tester.getSize(find.byType(HomeView)).height;
    for (final bottom in [100.0, 200.0, 300.0]) {
      tester.view.viewInsets = FakeViewPadding(bottom: bottom);
      await tester.pump();
    }
    expect(tester.getSize(find.byType(HomeView)).height, lessThan(before));
    expect(builds, 0);
  });

  for (final tab in [UiDestination.home, UiDestination.agenda]) {
    testWidgets('${tab.label}点击课程保留学期和周次', (tester) async {
      final navigation = AgendaNavigation(
        feature: AgendaFeature.schedule,
        term: '合成学期',
        week: 3,
      );
      final item = SchoolAgendaItem(
        key: SchoolAgendaKey(source: 'schedule', upstreamId: 'synthetic'),
        timing: AgendaTiming(
          kind: AgendaTimingKind.period,
          start: at(5, 10),
          end: at(5, 11),
        ),
        sortTime: at(5, 10),
        title: '合成课表课程',
        subtitle: '合成地点',
        statusLabel: '',
        upstreamStatus: AgendaUpstreamStatus(
          feature: AgendaFeature.schedule,
          completed: false,
        ),
        navigation: navigation,
        homeTodo: true,
      );
      final service = await opened(MemoryAgenda()..school.add(item));
      final queries = <ScheduleWeekKey>[];
      await mount(
        tester,
        tab: tab,
        queries: queries,
        service: service,
        homeClock: Clock.fixed(DateTime.utc(2026, 11, 5, 1)),
        project: (request) async => HomeTodoProjection([
          formatHomeTodo(
            AgendaEntry(
              school: item,
              timing: item.timing,
              sortTime: item.sortTime,
              completed: false,
              hidden: false,
              soon: true,
            ),
            now: homeCampusTime(request.now),
            navigation: agendaNavigation(navigation),
          ),
        ]),
      );
      final course = find.text(item.title).hitTestable();
      await tester.tap(course);
      if (tab == UiDestination.agenda) {
        await tester.pumpAndSettle();
        await tester.tap(find.text('查看原页面'));
      }
      await tester.pumpAndSettle();
      expect(queries, hasLength(1));
      expect(queries.first.term, navigation.term);
      expect(queries.first.week, navigation.week);
    });
  }
  testWidgets('周表组件直接打开指定学期和周次，不重新按日期选周', (tester) async {
    final queries = <ScheduleWeekKey>[];
    await mount(tester, queries: queries);
    for (final (term, week) in [('20261', 6), ('20252', 3)]) {
      final target = parseWidgetLaunch(
        'ubaa://widget/open?owner=fixture&target=schedule&term=$term&week=$week',
        owner: 'fixture',
      );
      expect(target, isNotNull);
      await tester
          .state<WidgetNavigationState>(find.byType(UbaaMainShell))
          .openWidget(
            target!,
            (_) async => fail('精确周链接不应重新选择日期对应的学期'),
            () => true,
          );
      await tester.pumpAndSettle();
      expect(queries.last.term, term);
      expect(queries.last.week, week);
      expect(find.widgetWithText(AppBar, '课表'), findsOneWidget);
    }
  });
  testWidgets('组件日程日期只使用一次，切回日程时显示今天', (tester) async {
    await mount(tester, homeClock: Clock.fixed(DateTime.utc(2026, 11, 16, 1)));
    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    final date = DateTime.utc(2026, 11, 20);
    await shell.openWidget(
      WidgetLaunch('agenda', date: date),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(
      tester.state<AgendaViewState>(find.byType(AgendaView)).focusDate,
      date,
    );
    for (final tab in [UiDestination.study, UiDestination.agenda]) {
      await tester.tap(find.byType(NavigationDestination).at(tab.index));
      await tester.pumpAndSettle();
    }
    expect(
      tester.state<AgendaViewState>(find.byType(AgendaView)).focusDate,
      DateTime.utc(2026, 11, 16),
    );
  });
  testWidgets('组件查周未返回时切页，迟到的结果不改变当前页面', (tester) async {
    final queries = <ScheduleWeekKey>[];
    await mount(tester, queries: queries);
    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    final week = Completer<Week?>();
    final pending = shell.openWidget(
      WidgetLaunch('schedule', date: DateTime.utc(2026, 11, 16)),
      (_) => week.future,
      () => true,
    );
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.study.index),
    );
    await tester.pumpAndSettle();
    week.complete(
      const Week(
        term: '合成学期',
        serialNumber: 3,
        name: '第3周',
        curWeek: false,
        startDate: '2026-11-16',
        endDate: '2026-11-22',
      ),
    );
    await pending;
    await tester.pump();
    expect(find.widgetWithText(AppBar, '学习'), findsOneWidget);
    expect(queries, isEmpty);
  });
  testWidgets('日程隐藏时不因组件日期查询，显示后定位并关闭搜索', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    final date = DateTime.utc(2026, 11, 20);
    Future<void> render({required bool visible, DateTime? initialDate}) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AgendaView(
                service: service,
                scopeKey: 1,
                route: ConnectionMode.direct,
                term: '',
                display: AgendaDisplayOptions(
                  now: DateTime.utc(2026, 11, 16),
                  visible: visible,
                  initialDate: initialDate,
                ),
                onOpenSchool: (_) {},
              ),
            ),
          ),
        );
    await render(visible: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('搜索日程'));
    await tester.pumpAndSettle();
    final state = tester.state<AgendaViewState>(find.byType(AgendaView));
    expect(state.searchVisible, isTrue);
    final previous = backend.lastQuery;
    await render(visible: false, initialDate: date);
    expect(backend.lastQuery, same(previous));
    await render(visible: true, initialDate: date);
    expect(state.focusDate, date);
    expect(state.searchVisible, isFalse);
  });
  testWidgets('组件日程定位和查看全部待办复用现有页面', (tester) async {
    await mount(tester);
    final shell = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    final date = DateTime.utc(2026, 11, 20);
    await shell.openWidget(
      WidgetLaunch('agenda', date: date),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    final agenda = tester.state<AgendaViewState>(find.byType(AgendaView));
    expect(agenda.focusDate, date);
    expect(agenda.todos, false);
    await shell.openWidget(
      const WidgetLaunch('agendaTodo'),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(agenda.todos, true);
    await shell.openWidget(
      WidgetLaunch('agenda', date: date),
      (_) async => null,
      () => true,
    );
    await tester.pumpAndSettle();
    expect(agenda.focusDate, date);
    expect(agenda.todos, false);
  });
  testWidgets('已登录但日程服务未启用时提示存储条件并禁用新建', (tester) async {
    await mount(tester, tab: UiDestination.agenda);
    expect(find.text('日程暂不可用，请检查设备安全存储是否已启用'), findsOneWidget);
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const ValueKey('agenda-create')),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('功能页点另一底栏后内容与选中项一致，再切到日程和学习保持一致', (tester) async {
    await mount(tester, tab: UiDestination.study);
    await openGrade(tester);
    expect(find.byType(NavigationBar), findsNothing);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.text('返回功能列表'), findsNothing);
    expect(find.text('返回上一层'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.campus.index),
    );
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(Card, FeatureId.cgyy.title).hitTestable(),
      findsOneWidget,
    );
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.agenda.index),
    );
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
    expect(
      find.byKey(const ValueKey('agenda-create')).hitTestable(),
      findsOneWidget,
    );
    // 日程页内左右滑动切换日期，回学习页改点底栏。
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.study.index),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '学习'), findsOneWidget);
    expect(
      find.widgetWithText(Card, FeatureId.grades.title).hitTestable(),
      findsOneWidget,
    );
  });
  testWidgets('从独立设置页回到底栏，宽窄切换后仍显示所选分组', (tester) async {
    await mount(tester, tab: UiDestination.settings);
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.campus.index),
    );
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(Card, FeatureId.cgyy.title).hitTestable(),
      findsOneWidget,
    );
    tester.view.physicalSize = const Size(1000, 874);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '学习'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(402, 874);
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(Card, FeatureId.grades.title).hitTestable(),
      findsOneWidget,
    );
  });
  testWidgets('切出首页保留 State 并停用可见性与 Ticker，切回恢复', (tester) async {
    await mount(tester);
    final home = find.byType(HomeView, skipOffstage: false);
    final state = tester.state(home);
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.study.index),
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '学习'), findsOneWidget);
    expect(tester.state(home), same(state));
    expect(tester.widget<HomeView>(home).visible, isFalse);
    expect(TickerMode.of(tester.element(home)), isFalse);
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.home.index),
    );
    await tester.pumpAndSettle();
    expect(tester.state(home), same(state));
    expect(tester.widget<HomeView>(home).visible, isTrue);
    expect(TickerMode.of(tester.element(home)), isTrue);
  });
  testWidgets('写入期间导航栏、系统返回与外部组件入口均锁定在当前分组', (tester) async {
    final writeGate = Completer<ActionResult>();
    await mount(
      tester,
      tab: UiDestination.study,
      onBykcCourseAction: (_, __) => writeGate.future,
      bykcCourse: '合成博雅',
    );
    tester.view.physicalSize = const Size(900, 874);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, FeatureId.bykc.title));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '选课'));
    await tester.pump();
    final popScope = tester.widget<PopScope<void>>(
      find.byType(PopScope<void>).first,
    );
    expect(popScope.canPop, isFalse);
    await tester
        .state<WidgetNavigationState>(find.byType(UbaaMainShell))
        .openWidget(
          WidgetLaunch('schedule', date: DateTime.utc(2026, 11, 16)),
          (_) async => fail('写入期间不读取周索引'),
          () => true,
        );
    await tester.pump();
    await tester.tap(find.byTooltip('校园'));
    await tester.pump();
    expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      UiDestination.study.index,
    );
    writeGate.complete(
      const ActionResult(
        operation: WriteOperation.bykcSelectCourse,
        success: true,
        message: '已选课',
      ),
    );
    await tester.pumpAndSettle();
  });
  testWidgets('换账号后底栏与分页同时回到新会话首页', (tester) async {
    await mount(tester);
    await tester.tap(
      find.byType(NavigationDestination).at(UiDestination.campus.index),
    );
    await tester.pumpAndSettle();
    await mount(tester, username: 'second-synthetic');
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.home.index,
    );
    expect(find.byType(HomeView).hitTestable(), findsOneWidget);
    expect(
      find.widgetWithText(Card, FeatureId.cgyy.title).hitTestable(),
      findsNothing,
    );
  });

  testWidgets('根标签打开底部弹窗时保留底栏且系统返回先关弹窗', (tester) async {
    await mount(tester);
    final homeContext = tester.element(find.byType(HomeView));
    unawaited(
      showModalBottomSheet<void>(
        context: homeContext,
        builder: (_) => const SizedBox(height: 120, child: Text('根标签临时弹层')),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('根标签临时弹层'), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>).first).canPop,
      isFalse,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('根标签临时弹层'), findsNothing);
    expect(find.byType(HomeView).hitTestable(), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>).first).canPop,
      isTrue,
    );
  });

  testWidgets('助手跨标签跳转到未访问的功能页和根标签页后，系统返回逐级回到首页而不退出应用', (tester) async {
    await mount(tester);
    final shellState = tester.state<WidgetNavigationState>(
      find.byType(UbaaMainShell),
    );
    shellState.assistantDevice()!.destination('grades')!.open();
    await tester.pumpAndSettle();
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>).first).canPop,
      isFalse,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.study.index,
    );
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>).first).canPop,
      isFalse,
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.home.index,
    );
    expect(
      tester.widget<PopScope<void>>(find.byType(PopScope<void>).first).canPop,
      isTrue,
    );
  });

  testWidgets('宽屏跨标签切换保留子栈，再次点击当前激活标签回根页', (tester) async {
    await mount(tester, tab: UiDestination.study);
    tester.view.physicalSize = const Size(900, 874);
    await tester.pumpAndSettle();

    await openGrade(tester);
    expect(find.widgetWithText(AppBar, FeatureId.grades.title), findsOneWidget);

    // 切到校园再切回学习，成绩子页仍保留在学习栈顶。
    await tester.tap(find.byTooltip('校园'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '校园'), findsOneWidget);

    await tester.tap(find.byTooltip('学习'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, FeatureId.grades.title), findsOneWidget);

    // 二次点击当前已激活的学习标签，弹出子栈回到学习根页。
    await tester.tap(find.byTooltip('学习'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '学习'), findsOneWidget);
  });

  testWidgets('设置页在600px宽窄断点之间对称衔接且不遗留脏栈', (tester) async {
    await mount(tester);
    tester.view.physicalSize = const Size(900, 874);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('设置'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate((w) => w is IconButton && w.tooltip == '设置'),
          )
          .isSelected,
      isTrue,
    );

    // 宽 -> 窄：保留设置页并压入「我的」栈顶，带返回按钮。
    tester.view.physicalSize = const Size(402, 874);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
    expect(find.byTooltip('返回'), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);

    // 窄 -> 宽（展开侧栏）：弹出「我的」二级设置路由并切回独立设置标签。
    tester.view.physicalSize = const Size(1024, 874);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);
    expect(
      tester.widget<ListTile>(find.widgetWithText(ListTile, '设置')).selected,
      isTrue,
    );

    // 切到「我的」应直接处于根页，不留双实例/脏栈。
    await tester.tap(find.text('synthetic').first);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '我的'), findsOneWidget);
    expect(find.byTooltip('返回'), findsNothing);

    // 缩窄后从「我的」进入设置再点返回，正常回到「我的」底栏根页。
    tester.view.physicalSize = const Size(402, 874);
    await tester.pumpAndSettle();
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '设置'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '我的'), findsOneWidget);
    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
      UiDestination.me.index,
    );
  });

  testWidgets('宽屏打开非关于工具页保持主标签高亮，矮窗口仍保留关于入口与顶栏对称右边距', (tester) async {
    await mount(tester, tab: UiDestination.campus);
    tester.view.physicalSize = const Size(900, 480);
    await tester.pumpAndSettle();

    // 600..999 矮窗口（height < 560）保持隐藏短标签且仍能找到并打开关于页。
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).labelType,
      NavigationRailLabelType.none,
    );
    expect(find.byTooltip('关于'), findsOneWidget);

    // 高度恢复至常规窗口（>= 560）时，中宽屏侧栏展示短标签。
    tester.view.physicalSize = const Size(900, 760);
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).labelType,
      NavigationRailLabelType.all,
    );
    tester.view.physicalSize = const Size(900, 480);
    await tester.pumpAndSettle();

    // 宽屏无 trailingAction 时，顶栏右侧同步控件与正文右边距（24px）对齐，不再贴死窗口右缘。
    final appBarRect = tester.getRect(find.byType(AppBar).first);
    final refreshRect = tester.getRect(
      find.descendant(
        of: find.byType(AppBar).first,
        matching: find.byType(UiSyncStatus),
      ),
    );
    expect(appBarRect.right - refreshRect.right, UbaaTheme.pagePadding(900));

    // 在校园标签打开校园邮箱二级页，侧边栏仍保持“校园”选中高亮。
    await tester.tap(find.text('校园邮箱'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '校园邮箱'), findsOneWidget);
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      UiDestination.campus.index,
    );
  });
}
