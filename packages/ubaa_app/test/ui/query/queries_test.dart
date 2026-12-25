import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../support/write_harness.dart';

void main() {
  for (final (feature, label, chip, expected) in [
    (FeatureId.signin, '每日课程', '未上课', FeatureQueryView.signinPending),
    (FeatureId.grades, '成绩', '已出成绩', FeatureQueryView.gradesScored),
    (FeatureId.evaluation, '评教', '待评课程', FeatureQueryView.evaluationPending),
  ]) {
    testWidgets('$label筛选点选$chip即提交派生视图', (tester) async {
      final received = await _mountAndSelectFilter(
        tester,
        feature: feature,
        title: label,
        chip: chip,
      );
      expect(received?.view, expected);
    });
  }
}

Future<FeatureQuery?> _mountAndSelectFilter(
  WidgetTester tester, {
  required FeatureId feature,
  required String title,
  required String chip,
}) async {
  FeatureQuery? received;
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        snapshots: {
          for (final id in FeatureId.values)
            id: FeatureSnapshot(
              feature: id,
              status: FeatureLoadStatus.success,
              summary: '已加载',
              details: id == feature
                  ? [FeatureDetail(title: title)]
                  : const <FeatureDetail>[],
            ),
        },
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onFeatureQuery: (actual, query) async {
          expect(actual, feature);
          received = query;
        },
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await openFeature(tester, feature);
  await openQueryPanel(tester);
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(ChoiceChip, chip));
  await tester.pumpAndSettle();
  return received;
}
