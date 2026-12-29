import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_app/ubaa_app.dart'
    show BykcChosenDetailKey, CoreSlotId, ResourceStore;
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/write_harness.dart';

ResourceStore _chosenSignStore() {
  const course = BykcChosenCourse(
    id: 901,
    courseId: 42,
    courseName: '合成课程',
    signEligibility: ActionEligibility.allowed,
    signOutEligibility: ActionEligibility.allowed,
    deselectEligibility: ActionEligibility.allowed,
    signConfig: BykcSignConfig(
      signPoints: <BykcSignPoint>[
        BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
      ],
    ),
  );
  const full = BykcCourseFullDetail(
    course: BykcCourseCatalogItem(
      course: BykcCourse(
        id: 42,
        courseName: '合成课程',
        status: BykcCourseStatus.selected,
        selected: true,
        selectEligibility: ActionEligibility.denied,
        deselectEligibility: ActionEligibility.allowed,
      ),
      audienceCampuses: <String>[],
      hasSignPoints: true,
    ),
    audienceColleges: <String>[],
    audienceTerms: <String>[],
    audienceGroups: <String>[],
  );
  final client = FakeBridgeSessionClient()
    ..remoteCoreData[CoreSlotId.bykcChosen] =
        const ReadResult<List<BykcChosenCourse>>(
          resolvedRoute: ConnectionMode.direct,
          data: <BykcChosenCourse>[course],
        )
    ..remoteDynamicData[const BykcChosenDetailKey(
      42,
    )] = const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
      resolvedRoute: ConnectionMode.direct,
      data: (course, full),
    );
  return ResourceStore(client: client);
}

Future<void> _openChosenDetail(WidgetTester tester) async {
  await openFeature(tester, FeatureId.bykc);
  await tester.tap(
    find.descendant(
      of: find.byType(SegmentedButton<BykcTab>),
      matching: find.text('已选'),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(Card, '合成课程'));
  await tester.pumpAndSettle();
}

void main() {
  for (final unknown in [false, true]) {
    testWidgets(unknown ? '结果未知只核对一次，保留原问题入口且不重新提交' : '写入成功后读取失败明确说明已提交', (
      tester,
    ) async {
      final store = _chosenSignStore();
      addTearDown(store.dispose);
      var writes = 0;
      var reads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: coordinatedShell(
            user: const UserSummary(username: 'fixture'),
            store: store,
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            onBykcSign: (_) async {
              writes++;
              if (unknown) {
                throw const UiError(
                  code: UbaaErrorCode.outcomeUnknown,
                  title: '结果未确认',
                  message: '请先核对，勿重复提交',
                  issueId: 'UBAA-commit',
                );
              }
              return const ActionResult(
                operation: WriteOperation.bykcSignCourse,
                success: true,
                message: '上课成功',
              );
            },
            onWriteCompleted: (op) async {
              reads++;
              throw const UiError(
                code: UbaaErrorCode.timeout,
                title: '超时',
                message: '读取超时',
                issueId: 'UBAA-read',
              );
            },
          ),
        ),
      );
      await _openChosenDetail(tester);
      await tester.tap(find.text('博雅上课'));
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(writes, 1);
      expect(find.textContaining(unknown ? '勿重复提交' : '已成功'), findsOneWidget);
      await tester.tap(find.text('错误详情'));
      await tester.pumpAndSettle();
      if (!unknown) {
        await tester.tap(find.text('官网正常？查看技术信息与反馈'));
        await tester.pumpAndSettle();
      }
      expect(
        find.textContaining(unknown ? 'UBAA-commit' : 'UBAA-read'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('直接写提交期间点击其他写按钮不发起第二次请求，完成后恢复可点', (tester) async {
    final store = _chosenSignStore();
    addTearDown(store.dispose);
    final gate = Completer<ActionResult>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: coordinatedShell(
          user: const UserSummary(username: 'synthetic'),
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
          onBykcSign: (_) {
            calls++;
            return gate.future;
          },
        ),
      ),
    );
    await _openChosenDetail(tester);
    await tester.tap(find.text('博雅上课'));
    await tester.pump();
    await tester.tap(find.text('博雅下课'));
    await tester.pump();
    expect(calls, 1);
    gate.complete(
      const ActionResult(
        operation: WriteOperation.bykcSignCourse,
        success: true,
        message: '合成上课成功',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成上课成功'), findsOneWidget);
  });
}
