import 'package:ubaa_app/src/ui/features/coursework/assignment_view.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_app/src/ui/features/signin/page.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_slot.dart';
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/common/feature_detail.dart';
import 'package:ubaa_app/src/ui/shared/refresh.dart' show PullToRefresh;
import 'package:ubaa_test_support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  // 固定在签到窗口内（北京时间 08:10）：结果不随测试运行时刻变化。
  testWidgets(
    '上课缺少目标时不从课程编号生成动作',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 28, 0, 10)), () async {
          final slot = ResourceSlot<ReadResult<List<SigninClass>>>(
            staleTime: const Duration(minutes: 4),
            backing: ResourceBacking.memoryOnly,
          );
          addTearDown(slot.dispose);
          slot.seed(
            const ReadResult<List<SigninClass>>(
              resolvedRoute: ConnectionMode.direct,
              data: [
                SigninClass(
                  courseId: '课程不是上课目标',
                  courseName: '合成上课课',
                  classBeginTime: '08:00',
                  classEndTime: '09:40',
                  signStatus: 0,
                  signinEligibility: ActionEligibility.unknown,
                ),
              ],
            ),
            updatedAt: DateTime.utc(2026, 10, 28, 0, 10),
          );
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: SigninPage(slot: slot, onRefresh: () async {}),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final button = find.widgetWithText(FilledButton, '上课');
          expect(button, findsOneWidget);
          expect(tester.widget<FilledButton>(button).onPressed, isNull);
        }),
  );
  testWidgets('SPOC 详情使用 typed 导航而非展示编号', (tester) async {
    final queries = <FeatureQuery>[];
    await showFeature(tester, FeatureId.spoc, [
      const FeatureDetail(
        title: '合成作业',
        fields: [FeatureField(label: '作业编号', value: '错误展示编号')],
        presentation: SpocAssignmentPresentation(
          courseId: 'c',
          courseName: '合成课程',
          assignmentId: 'a',
          status: AssignmentSubmissionStatus.unsubmitted,
          statusText: '未提交',
        ),
        readNavigation: FeatureReadNavigation(
          feature: FeatureId.spoc,
          query: FeatureQuery(
            view: FeatureQueryView.spocDetail,
            assignmentId: 'a',
          ),
        ),
      ),
    ], queries);
    await tester.tap(find.byType(AssignmentCard));
    await tester.pump();
    expect(queries.single.assignmentId, 'a');
  });

  testWidgets('批量题目归属正确且可按题名筛选', (tester) async {
    await showFeature(
      tester,
      FeatureId.judge,
      [judge('A', detail: true), judge('B', detail: true)],
      [],
      query: const FeatureQuery(view: FeatureQueryView.judgeBatchDetails),
    );
    await tester.enterText(searchField, 'B 的题目');
    await tester.pumpAndSettle();
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Text && widget.data == 'B 的题目',
      ),
      findsOneWidget,
    );
    expect(find.text('B 作业'), findsOneWidget);
    expect(find.text('A 作业'), findsNothing);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets('SPOC 超长作业内容在下拉刷新容器内可正常上下滑动：$platform', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final longBody = List.generate(
        80,
        (i) => '第 ${i + 1} 段作业说明：请按实验指导书完成全部测试并附运行截图与分析总结。',
      ).join('\n\n');
      const query = FeatureQuery(
        view: FeatureQueryView.spocDetail,
        assignmentId: 'long-1',
      );
      var refreshes = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(platform: platform),
          home: Scaffold(
            body: PullToRefresh(
              onRefresh: () async => refreshes++,
              child: AssignmentDetailView(
                feature: FeatureId.spoc,
                snapshot: FeatureSnapshot(
                  feature: FeatureId.spoc,
                  status: FeatureLoadStatus.success,
                  readContext: FeatureReadContext(
                    query: query,
                    requestRevision: 1,
                  ),
                  details: [
                    FeatureDetail(
                      title: '超长作业标题',
                      presentation: SpocAssignmentPresentation(
                        courseId: 'c1',
                        courseName: '计算机网络',
                        assignmentId: 'long-1',
                        status: AssignmentSubmissionStatus.unsubmitted,
                        statusText: '未提交',
                        isDetail: true,
                        contentPlainText: longBody,
                      ),
                    ),
                  ],
                ),
                query: query,
                onBack: () {},
                onRetry: () async {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byType(ListView);
      final position = tester
          .state<ScrollableState>(
            find
                .descendant(of: listFinder, matching: find.byType(Scrollable))
                .first,
          )
          .position;
      expect(position.maxScrollExtent, greaterThan(1000));
      expect(position.pixels, 0);

      // 起点落在“作业内容”正文区域内向上滑，页面应流畅下滚。
      await tester.dragFrom(const Offset(195, 650), const Offset(0, -450));
      await tester.pumpAndSettle();
      final afterDown = position.pixels;
      expect(afterDown, greaterThan(300));

      // 继续从屏幕中部正文区域向上滑，确认进入纯文本占满屏幕后仍可滑动。
      await tester.dragFrom(const Offset(195, 500), const Offset(0, -450));
      await tester.pumpAndSettle();
      expect(position.pixels, greaterThan(afterDown + 300));

      // 在纯文本占满屏幕时向下滑回顶部，不应卡死。
      final deepOffset = position.pixels;
      await tester.dragFrom(const Offset(195, 300), const Offset(0, 450));
      await tester.pumpAndSettle();
      expect(position.pixels, lessThan(deepOffset - 300));

      // 回到顶部后，在正文区域下拉仍可触发刷新，且长按正文仍可选择复制。
      position.jumpTo(0);
      await tester.pumpAndSettle();
      await tester.dragFrom(const Offset(195, 650), const Offset(0, 330));
      await tester.pumpAndSettle();
      expect(refreshes, 1);

      String? copied;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
            if (call.method == 'Clipboard.setData') {
              copied = (call.arguments as Map)['text'] as String;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null),
      );
      await tester.longPressAt(const Offset(195, 650));
      await tester.pumpAndSettle();
      Actions.invoke(
        tester.element(find.text(longBody)),
        CopySelectionTextIntent.copy,
      );
      await tester.pump();
      expect(copied, isNotNull);
      expect(copied, isNotEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}

FeatureDetail judge(String course, {bool detail = false}) => FeatureDetail(
  title: '$course 作业',
  presentation: JudgeAssignmentPresentation(
    courseId: course,
    courseName: '$course 课程',
    assignmentId: 'same',
    totalProblems: 1,
    submittedCount: 0,
    status: AssignmentSubmissionStatus.unsubmitted,
    statusText: '未提交',
    isDetail: detail,
    problems: detail
        ? [
            JudgeProblemPresentation(
              name: '$course 的题目',
              status: AssignmentSubmissionStatus.unsubmitted,
              statusText: '未提交',
            ),
          ]
        : [],
  ),
);
Future<void> showFeature(
  WidgetTester tester,
  FeatureId feature,
  List<FeatureDetail> details,
  List<FeatureQuery> queries, {
  FeatureQuery query = const FeatureQuery(),
  FeatureOverview? overview,
  FeatureLoadStatus? status,
  DataEvidence? evidence,
  GradesAggregateLoader? onLoadAllGrades,
  Size size = const Size(800, 1200),
  double textScale = 1,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  if ((feature == FeatureId.spoc || feature == FeatureId.judge) &&
      query.view != FeatureQueryView.summary) {
    final key = GlobalKey<FeatureDetailViewState>();
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          appBar: AppBar(
            actions: [
              IconButton(
                tooltip: '搜索与筛选',
                onPressed: () => key.currentState?.togglePanel(),
                icon: const Icon(Icons.search),
              ),
            ],
          ),
          body: AssignmentDetailView(
            key: key,
            feature: feature,
            snapshot: FeatureSnapshot(
              feature: feature,
              status: FeatureLoadStatus.success,
              details: details,
              readContext: FeatureReadContext(query: query, requestRevision: 1),
            ),
            query: query,
            onBack: () {},
            onRetry: () async {},
            onQuery: (query) async {
              queries.add(query);
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return;
  }
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: ShellFixture(
        user: const UserSummary(username: 'fixture'),
        initialDestination: UiDestination.forFeature(feature),
        snapshots: {
          for (final id in FeatureId.values)
            id: id == feature
                ? FeatureSnapshot(
                    feature: id,
                    status:
                        status ??
                        (details.isEmpty
                            ? FeatureLoadStatus.empty
                            : FeatureLoadStatus.success),
                    evidence: evidence,
                    details: details,
                    overview: overview,
                    readContext: FeatureReadContext(
                      query: query,
                      requestRevision: 1,
                    ),
                  )
                : FeatureSnapshot(feature: id),
        },
        onLoadAllGrades: onLoadAllGrades,
        onFeatureQuery: (_, query) async {
          queries.add(query);
        },
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  final card = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.widgetWithText(Card, feature.title),
  );
  await tester.ensureVisible(card);
  await tester.pumpAndSettle();
  await tester.tap(card);
  if (onLoadAllGrades != null) {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  } else {
    await tester.pumpAndSettle();
  }
}
