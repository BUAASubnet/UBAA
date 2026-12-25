import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../support/home_shell_harness.dart';

void main() {
  for (final enabled in [false, true]) {
    testWidgets(enabled ? '启用写入命令时显示领域操作入口' : '禁用写入命令时隐藏领域操作入口', (
      tester,
    ) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: ShellFixture(
            user: const UserSummary(username: 'student'),
            writeEnabled: enabled,
            snapshots: {
              for (final feature in FeatureId.values)
                feature: FeatureSnapshot(
                  feature: feature,
                  status: FeatureLoadStatus.success,
                  details: feature == FeatureId.bykc
                      ? const [
                          FeatureDetail(
                            title: '课程',
                            actions: [
                              BykcSelectAction(
                                courseId: 42,
                                eligibility: ActionEligibility.allowed,
                              ),
                            ],
                          ),
                        ]
                      : const [],
                ),
            },
            onBykcCourseAction: (_, __) async => const ActionResult(
              operation: WriteOperation.bykcSelectCourse,
              success: true,
              message: '已选课',
            ),
          ).build(),
        ),
      );
      await openFeature(tester, FeatureId.bykc);
      await tester.pumpAndSettle();
      expect(find.text('选课'), enabled ? findsOneWidget : findsNothing);
    });
  }
}
