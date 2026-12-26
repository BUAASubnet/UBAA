import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/features/coursework/assignment_content.dart'
    show AssignmentCard;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../support/home_shell_harness.dart';

void main() {
  testWidgets('希冀首批在继续加载时可见可打开，返回后继续未完成列表', (tester) async {
    final harness = await _showHarness(tester);
    final gate = Completer<Object?>();
    harness.client.onFetchCoreSlot = (id, _, _) =>
        id == CoreSlotId.judgeSummaries ? gate.future : Future.value(null);
    unawaited(
      harness.store.refreshCoreSlot(
        CoreSlotId.judgeSummaries,
        userInitiated: false,
        forceRefresh: true,
      ),
    );
    await tester.pump();
    expect(find.text('A 作业'), findsOneWidget);
    final target = find.byType(AssignmentCard).first;
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(harness.openedDetails, [
      const JudgeDetailKey(courseId: 'A', assignmentId: 'a'),
    ]);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('A 作业'), findsOneWidget);
    gate.complete(harness.initialList);
    await tester.pumpAndSettle();
  });

  testWidgets('手机单项返回后更换搜索仍能打开另一课程作业', (tester) async {
    final harness = await _showHarness(tester, size: const Size(402, 874));
    Future<void> search(String value) async {
      final field = searchField;
      await tester.ensureVisible(field);
      await tester.enterText(field, value);
      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
    }

    await search('A 课程');
    final detail = find.byType(AssignmentCard);
    await Scrollable.ensureVisible(tester.element(detail), alignment: .5);
    await tester.pumpAndSettle();
    expect(detail.hitTestable(), findsOneWidget);
    await tester.tap(detail);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await search('B 课程');
    final choice = find.byType(AssignmentCard);
    await tester.ensureVisible(choice);
    await tester.tap(choice);
    await tester.pumpAndSettle();
    expect(harness.openedDetails.last.courseId, 'B');
  });
}

final class _Harness {
  _Harness(this.client, this.store, this.initialList);

  final FakeBridgeSessionClient client;
  final ResourceStore store;
  final ReadResult<List<JudgeAssignmentSummary>> initialList;
  final openedDetails = <JudgeDetailKey>[];
}

Future<_Harness> _showHarness(
  WidgetTester tester, {
  Size size = const Size(800, 1200),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final initialList = ReadResult<List<JudgeAssignmentSummary>>(
    resolvedRoute: ConnectionMode.direct,
    data: [
      for (final course in ['A', 'B'])
        JudgeAssignmentSummary(
          courseId: course,
          courseName: '$course 课程',
          assignmentId: 'a',
          title: '$course 作业',
          totalProblems: 1,
          submittedCount: 0,
          submissionStatus: JudgeSubmissionStatus.unsubmitted,
          submissionStatusText: '未提交',
        ),
    ],
  );
  final client = FakeBridgeSessionClient();
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  final harness = _Harness(client, store, initialList);
  client.onFetchDynamicSlot = (key, _, _) async {
    if (key is JudgeDetailKey) {
      harness.openedDetails.add(key);
      return ReadResult<JudgeAssignmentDetail>(
        resolvedRoute: ConnectionMode.direct,
        data: JudgeAssignmentDetail(
          courseId: key.courseId,
          courseName: '${key.courseId} 课程',
          assignmentId: key.assignmentId,
          title: '${key.courseId} 子作业',
          totalProblems: 1,
          submittedCount: 0,
          submissionStatus: JudgeSubmissionStatus.unsubmitted,
          submissionStatusText: '未提交',
          problems: <JudgeProblem>[
            JudgeProblem(
              name: '${key.courseId} 的题目',
              status: JudgeSubmissionStatus.unsubmitted,
              statusText: '未提交',
            ),
          ],
        ),
      );
    }
    return null;
  };
  store.judgeSummaries.seed(initialList, updatedAt: DateTime.now());
  await tester.pumpWidget(
    MaterialApp(
      home: ShellFixture(
        user: const UserSummary(username: 'fixture'),
        store: store,
        initialDestination: UiDestination.study,
        snapshots: resolvedHomeSnapshots(),
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  final card = find.descendant(
    of: find.byType(CustomScrollView),
    matching: find.widgetWithText(Card, FeatureId.judge.title),
  );
  await tester.ensureVisible(card);
  await tester.tap(card);
  await tester.pumpAndSettle();
  return harness;
}
