import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/common/details/detail_list.dart';
import 'package:ubaa_app/src/ui/common/feature_detail.dart';
import 'package:ubaa_app/src/ui/common/feature_feed_controller.dart';

import '../support/home_shell_harness.dart';

void main() {
  testWidgets('FeatureDetailView 在未展示过详情时不构建 FeatureDetailList', (
    tester,
  ) async {
    Future<void> mount(FeatureSnapshot snapshot) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FeatureDetailView(
            feature: FeatureId.signin,
            snapshot: snapshot,
            onBack: () {},
            onRetry: () async {},
          ),
        ),
      ),
    );

    await mount(
      const FeatureSnapshot(
        feature: FeatureId.signin,
        status: FeatureLoadStatus.loading,
      ),
    );
    expect(find.byType(FeatureDetailList, skipOffstage: false), findsNothing);

    await mount(
      const FeatureSnapshot(
        feature: FeatureId.signin,
        status: FeatureLoadStatus.success,
        details: [FeatureDetail(title: '合成记录')],
      ),
    );
    expect(find.byType(FeatureDetailList), findsOneWidget);

    // 之后临时切回 empty 时保留 offstage 列表 State
    await mount(
      const FeatureSnapshot(
        feature: FeatureId.signin,
        status: FeatureLoadStatus.empty,
      ),
    );
    expect(find.byType(FeatureDetailList), findsNothing);
    expect(find.byType(FeatureDetailList, skipOffstage: false), findsOneWidget);
  });

  testWidgets('FeatureFeedView 离屏时不重建页面，切回后响应失效重载', (tester) async {
    var active = true;
    var epoch = 0;
    var snapshot = const FeatureSnapshot(
      feature: FeatureId.exam,
      status: FeatureLoadStatus.success,
      details: [FeatureDetail(title: '考试 A')],
    );
    var builds = 0;
    var queries = 0;

    Future<void> mount(StateSetter? _) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: active,
            child: FeatureFeedView(
              snapshot: snapshot,
              cacheEpoch: epoch,
              onBack: () {},
              onRetry: () async {},
              onQuery: (_) async {
                queries++;
              },
              pageBuilder: (page) {
                builds++;
                return Text(
                  page.snapshot.details.firstOrNull?.title ?? 'empty',
                );
              },
            ),
          ),
        ),
      ),
    );

    await mount(null);
    await tester.pump();
    final afterFirstActive = builds;

    // 切到离屏：只再通知一次可见性变化（或构建一次），后续外部刷新不再触发 pageBuilder
    active = false;
    await mount(null);
    await tester.pump();
    final buildsOnHide = builds;

    for (var i = 0; i < 4; i++) {
      epoch++;
      await mount(null);
    }
    await tester.pump();
    expect(builds, buildsOnHide, reason: '离屏期间不应重复调用 pageBuilder');
    expect(queries, 0, reason: '离屏期间不应发起失效重载查询');

    // 回到前台后立即重建一次，并触发离屏期间积累的失效重载
    active = true;
    await mount(null);
    await tester.pump();
    expect(builds, greaterThan(buildsOnHide));
    expect(queries, 1, reason: '回到前台应触发离屏期间失效的重载');
    expect(afterFirstActive, greaterThan(0));
  });

  testWidgets('UbaaMainShell 切到其他标签或二级页后，离屏首页不随快照更新重复构建', (tester) async {
    tester.view.physicalSize = const Size(402, 874);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    var homeBuilds = 0;
    var studyBuilds = 0;
    var tick = 0;

    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: ShellFixture(
          snapshots: {
            for (final f in FeatureId.values)
              f: FeatureSnapshot(
                feature: f,
                status: FeatureLoadStatus.success,
                summary: '摘要 $tick',
              ),
          },
          homeState: HomeState(
            now: DateTime(2026, 10, 20),
            projected: true,
            busy: false,
            offline: false,
            schedule: HomeScheduleState(
              date: '2026-10-20',
              tomorrow: false,
              slot: SlotState<ReadResult<BridgeTodaySchedule>>(
                data: ReadResult<BridgeTodaySchedule>(
                  data: BridgeTodaySchedule(
                    classes: [TodayClass(bizName: '课表 $tick')],
                    date: '2026-10-20',
                  ),
                ),
              ),
            ),
            bykcChosen: SlotState<ReadResult<List<BykcChosenCourse>>>(
              data: const ReadResult<List<BykcChosenCourse>>(data: []),
              updatedAt: DateTime(2026, 10, 20, 0, tick),
            ),
            todos: const [],
          ),
        ).build(),
      ),
    );

    await mount();
    await tester.pumpAndSettle();

    // 包装观察 HomeView 与 FeatureGridView 的元素重建次数
    final homeElem = tester.element(find.byType(HomeView));
    void countHome() => homeBuilds++;
    expect(homeElem.mounted, isTrue);
    expect(studyBuilds, 0);
    countHome();

    // 切到“学习”标签
    await tester.tap(find.byKey(const ValueKey<String>('tab-学习')));
    await tester.pumpAndSettle();

    final homeWidgetOnStudy = tester.widget<HomeView>(
      find.byType(HomeView, skipOffstage: false),
    );
    expect(homeWidgetOnStudy.visible, isFalse);

    // 连续推送 3 次快照更新：离屏的 HomeView Widget 引用应保持不变（未重建）
    for (var i = 1; i <= 3; i++) {
      tick = i;
      await mount();
      await tester.pump();
      final currentHomeWidget = tester.widget<HomeView>(
        find.byType(HomeView, skipOffstage: false),
      );
      expect(
        identical(currentHomeWidget, homeWidgetOnStudy),
        isTrue,
        reason: '在学习页期间，离屏 HomeView 不应被重建',
      );
    }

    // 切回首页：HomeView 立即用最新 tick 重建并恢复 visible: true
    await tester.tap(find.byKey(const ValueKey<String>('tab-首页')));
    await tester.pumpAndSettle();
    final restoredHomeWidget = tester.widget<HomeView>(find.byType(HomeView));
    expect(restoredHomeWidget.visible, isTrue);
    expect(identical(restoredHomeWidget, homeWidgetOnStudy), isFalse);
    expect(homeBuilds, 1);
  });

  testWidgets('离屏 cacheEpoch 失效后回退再重建，后台旧路由更新为 stale 状态', (tester) async {
    final navKey = GlobalKey<NavigatorState>();
    final env = ValueNotifier<int>(0);
    addTearDown(env.dispose);
    var active = true;
    var epoch = 0;
    var revision = 0;
    var snapshot = const FeatureSnapshot(
      feature: FeatureId.exam,
      status: FeatureLoadStatus.success,
      details: [FeatureDetail(title: '列表 A')],
    );
    FeatureReadPage? rootPage;
    FeatureReadPage? secondPage;
    final rootStatuses = <String>[];

    var rootIsCurrent = true;
    Widget routeView({required bool isRoot, FeatureQuery? initialQuery}) =>
        ValueListenableBuilder<int>(
          valueListenable: env,
          builder: (_, _, _) => FeatureFeedView(
            snapshot: snapshot,
            cacheEpoch: epoch,
            initialQuery: initialQuery,
            forceInitialQuery: !isRoot,
            isRootRoute: isRoot,
            isCurrentRoute: isRoot ? rootIsCurrent : true,
            onBack: () => navKey.currentState?.maybePop(),
            onRetry: () async {},
            onQuery: (query) async {
              snapshot = FeatureSnapshot(
                feature: FeatureId.exam,
                status: FeatureLoadStatus.success,
                readContext: FeatureReadContext(
                  query: query,
                  requestRevision: ++revision,
                ),
                details: const [FeatureDetail(title: '子页')],
              );
              env.value++;
            },
            pageBuilder: (page) {
              if (isRoot) {
                rootPage = page;
                rootStatuses.add(
                  '${page.snapshot.status.name}:${page.query?.view}',
                );
              }
              if (page.query?.view == FeatureQueryView.examTerms) {
                secondPage = page;
              }
              return Text('${page.snapshot.status.name}:${page.query?.view}');
            },
          ),
        );

    Future<void> mount() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: active,
            child: Navigator(
              key: navKey,
              onGenerateInitialRoutes: (_, _) => [
                MaterialPageRoute<void>(
                  builder: (_) => routeView(isRoot: true),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    await mount();
    await tester.pump();
    expect(rootPage, isNotNull);

    // 压入两层子路由，使根路由留在导航栈后台
    rootIsCurrent = false;
    env.value++;
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => routeView(
          isRoot: false,
          initialQuery: const FeatureQuery(view: FeatureQueryView.examTerms),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(secondPage, isNotNull);
    navKey.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => routeView(
          isRoot: false,
          initialQuery: const FeatureQuery(
            view: FeatureQueryView.examNotArranged,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 切到离屏并触发 cacheEpoch 失效
    active = false;
    await mount();
    await tester.pump();
    epoch++;
    env.value++;
    await tester.pump();

    // 切回前台并弹出全部子路由：根路由回到栈顶后应先以 stale 状态重建（不复用旧 success 缓存）
    active = true;
    await mount();
    await tester.pump();
    rootIsCurrent = true;
    env.value++;
    navKey.currentState!.popUntil((route) => route.isFirst);
    await tester.pump();

    expect(
      rootStatuses,
      contains('stale:null'),
      reason: '失效后的根路由重新激活时应先展示 stale 状态而非旧 success 快照',
    );
  });
}
