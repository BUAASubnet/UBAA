import '../support/home_shell_harness.dart';
import 'package:ubaa_test_support/home_todos.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_app/src/ui/common/feature_feed_controller.dart';

void main() {
  testWidgets('首页直达研讨室订单后缓存失效，返回仍直接退出到首页', (tester) async {
    final key = GlobalKey<FeatureFeedViewState>();
    var exits = 0;
    Future<void> mountFeed(int epoch) => tester.pumpWidget(
      MaterialApp(
        home: FeatureFeedView(
          key: key,
          snapshot: FeatureSnapshot(feature: FeatureId.cgyy),
          cacheEpoch: epoch,
          initialQuery: const FeatureQuery(view: FeatureQueryView.cgyyOrders),
          forceInitialQuery: true,
          isRootRoute: false,
          onBack: () => exits++,
          onRetry: () async {},
          onQuery: (_) async {},
          pageBuilder: (_) => const SizedBox(),
        ),
      ),
    );
    await mountFeed(0);
    await mountFeed(1);
    key.currentState!.widget.onBack();
    await tester.pump();
    expect(exits, 1);
  });
  for (final feature in [FeatureId.spoc, FeatureId.judge]) {
    testWidgets('${feature.title}首页直达详情首帧无列表，返回首页后分类入口恢复列表', (tester) async {
      final state = await mount(tester, feature);
      await tester.tap(find.text('测试作业1'));
      await tester.pump();
      expect(find.byType(AssignmentCard), findsNothing, reason: '首页目标首帧不显示父列表');
      await tester.pumpAndSettle();
      expect(find.text('详情作业1'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, '首页'), findsOneWidget);
      expect(state.queries, hasLength(1), reason: '返回首页不读取功能列表');
      await openFeature(tester, feature);
      expect(find.text('测试作业2'), findsOneWidget);
      await tester.tap(find.byType(AssignmentCard).first);
      await tester.pumpAndSettle();
      expect(find.text('详情作业1'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('测试作业2'), findsOneWidget, reason: '分类列表打开详情后返回父列表');
      await openFeature(tester, feature);
      expect(find.text('测试作业2'), findsOneWidget, reason: '功能卡入口始终打开列表');
    });
    testWidgets('${feature.title}只保留详情快照时功能入口恢复列表', (tester) async {
      final state = await mount(tester, feature, detailOnly: true);
      await openFeature(tester, feature);
      expect(find.text('测试作业2'), findsOneWidget);
      expect(state.queries.single.view, FeatureQueryView.summary);
    });
  }
  testWidgets('博雅只保留详情快照时功能入口恢复列表', (tester) async {
    expect(
      uiIsDetailOnlySnapshot(
        FeatureSnapshot(
          feature: FeatureId.bykc,
          status: FeatureLoadStatus.success,
        ),
        const FeatureQuery(
          view: FeatureQueryView.bykcChosenCourses,
          courseId: '71',
        ),
      ),
      isTrue,
    );
    expect(
      uiIsDetailOnlySnapshot(
        FeatureSnapshot(
          feature: FeatureId.cgyy,
          status: FeatureLoadStatus.success,
        ),
        const FeatureQuery(view: FeatureQueryView.cgyyOrderDetail),
      ),
      isTrue,
    );
    final queries = <FeatureQuery>[];
    var snapshot = FeatureSnapshot(
      feature: FeatureId.bykc,
      status: FeatureLoadStatus.success,
      readContext: FeatureReadContext(
        query: const FeatureQuery(
          view: FeatureQueryView.bykcDetail,
          courseId: '71',
        ),
        requestRevision: 1,
      ),
      details: const [
        FeatureDetail(
          title: '合成博雅详情',
          presentation: BykcCoursePresentation(
            id: 71,
            courseName: '合成博雅详情',
            status: BykcCourseStatus.available,
            selected: false,
            isDetail: true,
          ),
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: StatefulBuilder(
          builder: (context, setState) => ShellFixture(
            initialDestination: UiDestination.study,
            snapshots: resolvedHomeSnapshots({FeatureId.bykc: snapshot}),
            onFeatureQuery: (feature, query) async {
              queries.add(query);
              setState(
                () => snapshot = FeatureSnapshot(
                  feature: feature,
                  status: FeatureLoadStatus.success,
                  readContext: FeatureReadContext(
                    query: query,
                    requestRevision: queries.length + 1,
                  ),
                  details: const [
                    FeatureDetail(
                      title: '合成博雅目录课程',
                      presentation: BykcCoursePresentation(
                        id: 88,
                        courseName: '合成博雅目录课程',
                        status: BykcCourseStatus.available,
                        selected: false,
                      ),
                    ),
                  ],
                ),
              );
            },
          ).build(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    expect(queries.single.view, FeatureQueryView.summary);
    expect(find.text('合成博雅目录课程'), findsOneWidget);
    expect(find.text('合成博雅详情'), findsNothing);
  });
}

Future<_HarnessState> mount(
  WidgetTester tester,
  FeatureId feature, {
  bool detailOnly = false,
}) async {
  tester.view.physicalSize = const Size(1000, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: _Harness(feature: feature, detailOnly: detailOnly),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<_HarnessState>(find.byType(_Harness));
}

class _Harness extends StatefulWidget {
  const _Harness({required this.feature, required this.detailOnly});
  final FeatureId feature;
  final bool detailOnly;
  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final queries = <FeatureQuery>[];
  int revision = 1;
  late FeatureSnapshot snapshot;
  FeatureQuery get detailQuery => FeatureQuery(
    view: widget.feature == FeatureId.spoc
        ? FeatureQueryView.spocDetail
        : FeatureQueryView.judgeDetail,
    courseId: widget.feature == FeatureId.judge ? '1' : null,
    assignmentId: '1',
  );
  @override
  void initState() {
    super.initState();
    snapshot = makeSnapshot(
      widget.detailOnly ? detailQuery : const FeatureQuery(),
    );
  }

  FeatureSnapshot makeSnapshot(FeatureQuery query) {
    final child = query.view != FeatureQueryView.summary;
    return FeatureSnapshot(
      feature: widget.feature,
      status: FeatureLoadStatus.success,
      readContext: FeatureReadContext(query: query, requestRevision: revision),
      details: [
        for (final id in child ? ['1'] : ['1', '2'])
          FeatureDetail(
            title: '${child ? '详情' : '测试'}作业$id',
            presentation: widget.feature == FeatureId.spoc
                ? SpocAssignmentPresentation(
                    courseId: '1',
                    courseName: '测试课程',
                    assignmentId: id,
                    dueTime: '2099-12-01 23:59:00',
                    status: AssignmentSubmissionStatus.unsubmitted,
                    statusText: '未提交',
                    isDetail: child,
                  )
                : JudgeAssignmentPresentation(
                    courseId: '1',
                    courseName: '测试课程',
                    assignmentId: id,
                    dueTime: '2099-12-01 23:59:00',
                    totalProblems: 1,
                    submittedCount: 0,
                    status: AssignmentSubmissionStatus.unsubmitted,
                    statusText: '未提交',
                    isDetail: child,
                  ),
            readNavigation: child
                ? null
                : FeatureReadNavigation(
                    feature: widget.feature,
                    query: detailQuery,
                  ),
          ),
      ],
    );
  }

  Future<void> query(FeatureId feature, FeatureQuery query) async {
    queries.add(query);
    setState(() {
      revision++;
      snapshot = makeSnapshot(query);
    });
  }

  @override
  Widget build(BuildContext context) => HomeShellHarness(
    project: homeTodoFixture,
    fixture: ShellFixture(
      snapshots: resolvedHomeSnapshots({widget.feature: snapshot}),
      onRetryFeature: (feature) => query(feature, const FeatureQuery()),
      onFeatureQuery: query,
    ),
  );
}
