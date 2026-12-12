import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../support/navigation.dart';
import '../support/write_harness.dart';

void main() {
  for (final unknown in [false, true]) {
    testWidgets(unknown ? '结果未知只核对一次，保留原问题入口且不重新提交' : '写入成功后读取失败明确说明已提交', (
      tester,
    ) async {
      var writes = 0;
      var reads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: coordinatedShell(
            user: const UserSummary(username: 'fixture'),
            snapshots: {
              FeatureId.bykc: const FeatureSnapshot(
                feature: FeatureId.bykc,
                status: FeatureLoadStatus.success,
                details: [
                  FeatureDetail(
                    title: '课程',
                    actions: [
                      BykcSignAction(
                        courseId: 42,
                        kind: BykcSignKind.signIn,
                        eligibility: ActionEligibility.allowed,
                        requiresCoordinates: false,
                      ),
                    ],
                  ),
                ],
              ),
            },
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            onBykcSign: (_, {lat, lng}) async {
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
      await openFeature(tester, FeatureId.bykc);
      await tester.pumpAndSettle();
      await tester.tap(find.text('博雅上课'));
      await tester.pumpAndSettle();
      expect(reads, 1);
      expect(writes, 1);
      expect(find.textContaining(unknown ? '勿重复提交' : '已成功'), findsOneWidget);
      await tester.tap(find.text('错误详情'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining(unknown ? 'UBAA-commit' : 'UBAA-read'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('直接写提交期间点击其他写按钮不发起第二次请求，完成后恢复可点', (tester) async {
    final gate = Completer<ActionResult>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: coordinatedShell(
          user: const UserSummary(username: 'synthetic'),
          snapshots: {
            for (final feature in FeatureId.values)
              feature: FeatureSnapshot(
                feature: feature,
                status: FeatureLoadStatus.success,
                details: feature == FeatureId.bykc
                    ? const [
                        FeatureDetail(
                          title: '合成课程',
                          actions: [
                            BykcSignAction(
                              courseId: 42,
                              kind: BykcSignKind.signIn,
                              eligibility: ActionEligibility.allowed,
                              requiresCoordinates: false,
                            ),
                            BykcSignAction(
                              courseId: 42,
                              kind: BykcSignKind.signOut,
                              eligibility: ActionEligibility.allowed,
                              requiresCoordinates: false,
                            ),
                          ],
                        ),
                      ]
                    : const [],
              ),
          },
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
          onBykcSign: (_, {double? lat, double? lng}) {
            calls++;
            return gate.future;
          },
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();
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
