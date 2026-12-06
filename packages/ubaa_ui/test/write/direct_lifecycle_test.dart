import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../support/navigation.dart';
import '../support/write_harness.dart';

void main() {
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
