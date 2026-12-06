import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../navigation.dart';
import '../write_harness.dart';

Future<int> fixturePumpBykcError(WidgetTester tester, Object error) async {
  var writeCompletedCalls = 0;
  final snapshots = <FeatureId, FeatureSnapshot>{
    for (final feature in FeatureId.values)
      feature: FeatureSnapshot(
        feature: feature,
        status: FeatureLoadStatus.success,
        summary: '已加载',
        details: feature == FeatureId.bykc
            ? const <FeatureDetail>[
                FeatureDetail(
                  title: '课程',
                  actions: <FeatureAction>[
                    BykcSelectAction(
                      courseId: 42,
                      eligibility: ActionEligibility.allowed,
                    ),
                  ],
                ),
              ]
            : const <FeatureDetail>[],
      ),
  };
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        snapshots: snapshots,
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onBykcCourseAction: (_, __) async => throw error,
        onWriteCompleted: (_, __) async => writeCompletedCalls++,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await openFeature(tester, FeatureId.bykc);
  await tester.pumpAndSettle();
  await tester.tap(find.text('选课'));
  await tester.pumpAndSettle();
  final confirm = find.widgetWithText(FilledButton, '确认');
  if (confirm.evaluate().isNotEmpty) {
    await tester.tap(confirm);
    await tester.pumpAndSettle();
  }
  return writeCompletedCalls;
}
