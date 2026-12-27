import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_filters.dart';
import 'package:ubaa_app/src/ui/features/coursework/page.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'content_test.dart' show showTypedFeature;

JudgeAssignmentSummary assignment(
  String title,
  JudgeSubmissionStatus status,
  String? due,
) => JudgeAssignmentSummary(
  courseId: 'c',
  courseName: '合成课程',
  assignmentId: title,
  title: title,
  submissionStatus: status,
  submissionStatusText: status.name,
  totalProblems: 2,
  submittedCount: 0,
  startTime: title == '稍后' ? '2098-01-01T00:00:00' : '2098-02-01T00:00:00',
  dueTime: due,
);

void main() {
  test('旧版日期边界、未知日期、状态互斥和排序方向', () {
    final now = DateTime(2026, 10, 23, 12);
    final source = [
      assignment('截止相等', JudgeSubmissionStatus.partial, '2026-10-23 12:00:00'),
      assignment(
        '刚截止',
        JudgeSubmissionStatus.unsubmitted,
        '2026-10-23 11:59:59',
      ),
      assignment(
        '未知日期',
        JudgeSubmissionStatus.unsubmitted,
        '2026-02-30 00:00:00',
      ),
      assignment(
        '较早',
        JudgeSubmissionStatus.unsubmitted,
        '2099-01-01 00:00:00',
      ),
      assignment('稍后', JudgeSubmissionStatus.partial, '2099-02-01 00:00:00'),
      assignment('已完成', JudgeSubmissionStatus.submitted, null),
      assignment('未知状态', JudgeSubmissionStatus.unknown, null),
    ];
    List<String> titles(AssignmentListFilters filters, {String search = ''}) =>
        filters
            .applyJudge(source, search, now: now)
            .map((d) => d.title)
            .toList();
    const defaults = AssignmentListFilters();
    expect(titles(defaults), ['截止相等', '较早', '稍后', '未知日期']);
    expect(titles(defaults.copyWith(ascending: false)), [
      '未知日期',
      '稍后',
      '较早',
      '截止相等',
    ]);
    expect(titles(defaults.copyWith(byStart: true)).first, '稍后');
    expect(titles(defaults, search: ' 合成课程 '), titles(defaults));
    expect(titles(defaults, search: 'unsubmitted'), isEmpty);
    final expired = defaults.copyWith(showExpired: true);
    expect(expired.onlyUnfinished, isFalse);
    expect(titles(expired), containsAll(['刚截止', '已完成', '未知状态']));
    expect(expired.copyWith(onlyUnfinished: true).onlyUnfinished, isFalse);
    expect(expired.copyWith(showExpired: false).onlyUnfinished, isFalse);
  });

  testWidgets('历史范围通过独立按钮读取一次，随后切换条件仅过滤已有数据', (tester) async {
    var historyFetches = 0;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key == const JudgeSummariesKey(includeExpired: true)) {
          historyFetches++;
          return ReadResult<List<JudgeAssignmentSummary>>(
            resolvedRoute: ConnectionMode.direct,
            data: [
              assignment('当前', JudgeSubmissionStatus.unsubmitted, null),
              assignment(
                '历史',
                JudgeSubmissionStatus.unsubmitted,
                '2000-01-01 00:00:00',
              ),
            ],
          );
        }
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.judgeSummaries.seed(
      ReadResult<List<JudgeAssignmentSummary>>(
        resolvedRoute: ConnectionMode.direct,
        data: [assignment('当前', JudgeSubmissionStatus.unsubmitted, null)],
      ),
      updatedAt: DateTime.now(),
    );
    await showTypedFeature(tester, FeatureId.judge, store);
    await openQueryPanel(tester);
    expect(find.text('加载历史作业'), findsNothing);
    await tester.tap(find.text('显示已截止'));
    await tester.pumpAndSettle();
    expect(historyFetches, 0);
    expect(find.text('加载历史作业'), findsOneWidget);
    await tester.ensureVisible(find.text('加载历史作业'));
    await tester.tap(find.text('加载历史作业'));
    await tester.pumpAndSettle();
    expect(historyFetches, 1);
    await openQueryPanel(tester);
    for (var i = 0; i < 4; i++) {
      await tester.tap(find.text('显示已截止'));
      await tester.pumpAndSettle();
    }
    expect(historyFetches, 1);
  });

  testWidgets('默认只展示未截止未完成，筛选排序搜索不发起读取', (tester) async {
    var fetches = 0;
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (_, _, _) async {
        fetches++;
        return null;
      }
      ..onFetchCoreSlot = (_, _, _) async {
        fetches++;
        return null;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    const key = JudgeSummariesKey(includeExpired: true);
    store
        .dynamicSlot<ReadResult<List<JudgeAssignmentSummary>>>(key)
        .seed(
          ReadResult<List<JudgeAssignmentSummary>>(
            resolvedRoute: ConnectionMode.direct,
            data: [
              assignment(
                '稍后',
                JudgeSubmissionStatus.partial,
                '2099-02-01T00:00:00',
              ),
              assignment(
                '较早',
                JudgeSubmissionStatus.unsubmitted,
                '2099-01-01T00:00:00',
              ),
              assignment(
                '已完成',
                JudgeSubmissionStatus.submitted,
                '2099-01-01T00:00:00',
              ),
              assignment(
                '历史',
                JudgeSubmissionStatus.unsubmitted,
                '2000-01-01T00:00:00',
              ),
              assignment('未知', JudgeSubmissionStatus.unknown, null),
            ],
          ),
          updatedAt: DateTime.now(),
        );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: JudgePage(
            store: store,
            cacheEpoch: 0,
            initialIncludeExpired: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsNothing);
    expect(find.text('历史'), findsNothing);
    expect(find.text('未知'), findsNothing);
    expect(
      tester.getTopLeft(find.text('较早')).dy,
      lessThan(tester.getTopLeft(find.text('稍后')).dy),
    );
    await openQueryPanel(tester);
    await tester.tap(find.text('显示已截止'));
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('历史'), findsOneWidget);
    await openQueryPanel(tester);
    await tester.tap(find.text('降序'));
    await closeQueryPanel(tester);
    await tester.enterText(searchField, '稍后');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(searchText(tester), '稍后');
    expect(find.widgetWithText(Card, '稍后'), findsOneWidget);
    expect(find.text('较早'), findsNothing);
    expect(fetches, 0);
  });
}
