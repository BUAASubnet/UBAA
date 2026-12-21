import 'package:ubaa_ui/src/features/coursework/assignment_view.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_ui/src/common/feature_detail.dart';
import '../../support/navigation.dart';
import '../../support/home_shell_harness.dart';

void main() {
  // 固定在签到窗口内（北京时间 08:10）：结果不随测试运行时刻变化。
  testWidgets(
    '上课缺少目标时不从课程编号生成动作',
    (tester) =>
        withClock(Clock.fixed(DateTime.utc(2026, 10, 28, 0, 10)), () async {
          await showFeature(tester, FeatureId.signin, [
            const FeatureDetail(
              title: '合成上课课',
              presentation: SigninPresentation(
                courseId: '课程不是上课目标',
                classBeginTime: '08:00',
                classEndTime: '09:40',
                signStatus: 0,
              ),
            ),
          ], []);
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
        gradesAccess: GradesDetailAccess(loadAllGrades: onLoadAllGrades),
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
