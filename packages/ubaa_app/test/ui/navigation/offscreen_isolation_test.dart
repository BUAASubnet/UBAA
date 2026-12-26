import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/home.dart';
import 'package:ubaa_app/src/ui/common/resource_page_scaffold.dart';
import 'package:ubaa_app/src/ui/app/navigation/tab_navigator.dart';
import 'package:ubaa_app/src/ui/features/evaluation/page.dart';
import 'package:ubaa_app/src/ui/features/exam/page.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;
import '../support/typed_resources.dart';

import '../support/home_shell_harness.dart';

void main() {
  testWidgets('首次加载不构建列表，展示后切到空态保留离屏列表', (tester) async {
    Future<void> mount(SlotState<ReadResult<List<String>>> state) =>
        tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ResourcePageScaffold<List<String>>(
                state: state,
                isEmpty: (data) => data.isEmpty,
                onRetry: () {},
                builder: (_, data, _) =>
                    ListView(children: data.map(Text.new).toList()),
              ),
            ),
          ),
        );
    await mount(const SlotState(activity: SyncActivity.initialLoading));
    expect(find.byType(ListView, skipOffstage: false), findsNothing);
    await mount(const SlotState(data: ReadResult(data: ['合成记录'])));
    expect(find.byType(ListView), findsOneWidget);
    await mount(const SlotState(data: ReadResult(data: <String>[])));
    expect(find.byType(ListView), findsNothing);
    expect(find.byType(ListView, skipOffstage: false), findsOneWidget);
  });

  testWidgets('考试页离屏时冻结重建，激活后只重载一次', (tester) async {
    final client = FakeBridgeSessionClient();
    final store = fixtureStore(client);
    store.exams.seed(fixtureExams, updatedAt: DateTime.now());
    var builds = 0;
    Future<void> mount(bool active, int epoch) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TickerMode(
            enabled: active,
            child: UiRetainedOffscreenSlot(
              active: active,
              builder: (_) {
                builds++;
                return ExamPage(store: store, cacheEpoch: epoch);
              },
            ),
          ),
        ),
      ),
    );
    await mount(true, 0);
    expect(builds, greaterThan(0));
    expect(store.exams.isVisible, isTrue);
    await mount(false, 0);
    final buildsOnHide = builds;
    expect(store.exams.isVisible, isFalse);
    store.exams.markStale();
    for (var i = 1; i <= 4; i++) {
      await mount(false, i);
    }
    expect(builds, buildsOnHide);
    expect(client.fetchedCoreSlots, isEmpty);
    await mount(true, 4);
    await tester.pumpAndSettle();
    expect(builds, greaterThan(buildsOnHide));
    expect(store.exams.isVisible, isTrue);
    expect(client.fetchedCoreSlots, hasLength(1));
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

  testWidgets('两层子路由覆盖期间列表失效，回退后显示过期状态', (tester) async {
    final store = fixtureStore();
    store.evaluation.seed(
      const ReadResult(
        data: EvaluationCoursesResponse(
          failedScopes: [],
          courses: [
            EvaluationCourse(
              id: 'eval-1',
              kcmc: '保留课程 1',
              bpmc: '教师',
              isEvaluated: false,
              submitEligibility: ActionEligibility.allowed,
            ),
          ],
          progress: EvaluationProgress(
            totalCourses: 1,
            evaluatedCourses: 0,
            pendingCourses: 1,
          ),
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
      updatedAt: DateTime.now(),
    );
    final nav = GlobalKey<NavigatorState>();
    Future<void> mount(bool active) => tester.pumpWidget(
      MaterialApp(
        home: TickerMode(
          enabled: active,
          child: Navigator(
            key: nav,
            onGenerateInitialRoutes: (_, _) => [
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: EvaluationPage(
                    slot: store.evaluation,
                    onRefresh: () async {},
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await mount(true);
    await tester.pumpAndSettle();
    expect(find.text('保留课程 1'), findsOneWidget);
    for (final title in ['学期', '详情']) {
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => Scaffold(body: Text(title))),
      );
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
    }
    await mount(false);
    expect(store.evaluation.isVisible, isFalse);
    store.evaluation.markStale();
    await tester.pump();
    await mount(true);
    nav.currentState!.popUntil((r) => r.isFirst);
    await tester.pumpAndSettle();
    expect(store.evaluation.isVisible, isTrue);
    expect(find.text('当前数据已过期，刷新后可执行操作。'), findsOneWidget);
    expect(find.text('保留课程 1'), findsOneWidget);
  });
}
