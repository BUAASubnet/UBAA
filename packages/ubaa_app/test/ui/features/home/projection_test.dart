import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_test_support/home_todos.dart';

import '../../support/home_harness.dart';

void main() {
  for (final feature in [FeatureId.spoc, FeatureId.exam]) {
    testWidgets('${feature.title}首页重建复用后仍响应来源替换与时间推进', (tester) async {
      var projectVisible = true;
      var now = DateTime.parse('2026-10-24T00:00:00+08:00');
      final store = ResourceStore();
      addTearDown(store.dispose);
      final snapshots = {
        for (final id in FeatureId.values)
          id: FeatureSnapshot(feature: id, status: FeatureLoadStatus.empty),
      };
      void seedSource(String title) {
        if (feature == FeatureId.exam) {
          store.exams.seed(
            ReadResult<ExamArrangement>(
              data: ExamArrangement(
                arranged: [
                  Exam(
                    courseName: title,
                    examDate: '2026-10-25',
                    startTime: '10:00',
                    endTime: '12:00',
                    examPlace: '合成考场',
                    examSeatNo: '8',
                  ),
                ],
                notArranged: const [],
              ),
            ),
            updatedAt: now,
          );
          snapshots[FeatureId.exam] = const FeatureSnapshot(
            feature: FeatureId.exam,
            status: FeatureLoadStatus.success,
          );
        } else {
          store.spocAssignments.seed(
            ReadResult<SpocAssignments>(
              data: SpocAssignments(
                termCode: '2026-2027-1',
                assignments: [
                  SpocAssignmentSummary(
                    courseId: 'c',
                    courseName: '合成课程',
                    assignmentId: 'a',
                    title: title,
                    dueTime: '2026-10-25 12:00:00',
                    submissionStatus: SpocSubmissionStatus.unsubmitted,
                    submissionStatusText: '未提交',
                  ),
                ],
              ),
            ),
            updatedAt: now,
          );
          snapshots[feature] = FeatureSnapshot(
            feature: feature,
            status: FeatureLoadStatus.success,
          );
        }
      }

      seedSource('初始任务');
      late StateSetter rebuild;
      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return MaterialApp(
              home: Scaffold(
                body: HomeHarness(
                  store: store,
                  onProjectTodos: (r) =>
                      homeTodoFixture(r, visible: projectVisible),
                  user: null,
                  visible: true,
                  cacheEpoch: 0,
                  homeClock: Clock(() => now),
                  snapshots: snapshots,
                  onFeatureTap: (_) {},
                  onRetryFeature: (_) async {},
                  onRefresh: () async {},
                  onLoadSupplement: (_, _) async =>
                      const ReadResult<List<Week>>(data: <Week>[]),
                  onTodoTap: (_) {},
                ),
              ),
            );
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('初始任务'), findsOneWidget);
      rebuild(() {});
      await tester.pump();
      expect(find.text('初始任务'), findsOneWidget);
      rebuild(() => seedSource('更新任务'));
      await tester.pumpAndSettle();
      expect(find.text('更新任务'), findsOneWidget);
      projectVisible = false;
      now = DateTime.parse('2026-10-26T00:00:00+08:00');
      await tester.pump(const Duration(minutes: 1));
      expect(find.text('当前没有待办'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('首次投影前占位，投影被取代与补登录暂停期间保留已有内容', (tester) async {
    final gate = Completer<void>();
    var conflicts = 1;
    Future<HomeTodoProjection> flaky(HomeTodoRequest r) async {
      await gate.future;
      // 后端缓存代次变化（如共享账号重新绑定）会让在途投影以冲突结束。
      if (conflicts-- > 0) {
        throw const AgendaException(AgendaFailure.superseded);
      }
      return homeTodoFixture(r);
    }

    HomeTodoReader? reader = flaky;
    final store = ResourceStore();
    addTearDown(store.dispose);
    void seedExam() {
      store.exams.seed(
        const ReadResult<ExamArrangement>(
          data: ExamArrangement(
            arranged: [
              Exam(
                courseName: '缓存考试',
                examDate: '2026-10-25',
                startTime: '14:00',
                endTime: '16:00',
                examPlace: '合成考场',
                examSeatNo: '8',
              ),
            ],
            notArranged: [],
          ),
        ),
        updatedAt: DateTime.parse('2026-10-25T11:00:00+08:00'),
      );
    }

    seedExam();
    final snapshots = {
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.empty,
        ),
      FeatureId.exam: const FeatureSnapshot(
        feature: FeatureId.exam,
        status: FeatureLoadStatus.success,
      ),
    };
    late StateSetter rebuild;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, setState) {
          rebuild = setState;
          return MaterialApp(
            home: Scaffold(
              body: HomeHarness(
                store: store,
                onProjectTodos: reader,
                user: null,
                visible: true,
                cacheEpoch: 0,
                homeClock: Clock.fixed(
                  DateTime.parse('2026-10-25T11:00:00+08:00'),
                ),
                snapshots: Map.of(snapshots),
                onFeatureTap: (_) {},
                onRetryFeature: (_) async {},
                onRefresh: () async {},
                onLoadSupplement: (_, _) async =>
                    const ReadResult<List<Week>>(data: <Week>[]),
                onTodoTap: (_) {},
              ),
            ),
          );
        },
      ),
    );
    await tester.pump();
    await tester.pump();
    // 缓存已在，只是投影还没算完：不能先告诉学生“没有待办”。
    expect(find.text('当前没有待办'), findsNothing);
    gate.complete();
    await tester.pump();
    await tester.pump();
    // 首次投影被取代：仍占位，不显示失败提示，稍后自动重算。
    expect(find.text('当前没有待办'), findsNothing);
    expect(find.text('完成状态暂时无法显示，请刷新'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('缓存考试'), findsOneWidget);

    // 已显示待办后再次被取代：保留原有待办，不清空也不报错。
    conflicts = 1;
    rebuild(seedExam);
    await tester.pump();
    await tester.pump();
    expect(find.text('缓存考试'), findsOneWidget);
    expect(find.text('完成状态暂时无法显示，请刷新'), findsNothing);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump();
    expect(find.text('缓存考试'), findsOneWidget);

    // 同账号补登录暂停投影，继续显示已取得的待办。
    rebuild(() => reader = null);
    await tester.pump();
    expect(find.text('缓存考试'), findsOneWidget);
    expect(find.text('当前没有待办'), findsNothing);
    rebuild(() => reader = homeTodoFixture);
    await tester.pumpAndSettle();
    expect(find.text('缓存考试'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
