import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show BykcCoursesKey, ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/home_shell_harness.dart';

void main() {
  for (final enabled in [false, true]) {
    testWidgets(enabled ? '启用写入命令时显示领域操作入口' : '禁用写入命令时隐藏领域操作入口', (
      tester,
    ) async {
      final client = FakeBridgeSessionClient()
        ..remoteDynamicData[const BykcCoursesKey(
          page: 1,
          size: 20,
          all: true,
        )] = const ReadResult<BykcCourseCatalogPage>(
          resolvedRoute: ConnectionMode.direct,
          pagination: PageInfo(page: 1, size: 20, total: 1, totalPages: 1),
          data: BykcCourseCatalogPage(
            complete: true,
            content: <BykcCourseCatalogItem>[
              BykcCourseCatalogItem(
                course: BykcCourse(
                  id: 42,
                  courseName: '课程',
                  status: BykcCourseStatus.available,
                  selected: false,
                  selectEligibility: ActionEligibility.allowed,
                  deselectEligibility: ActionEligibility.denied,
                ),
                audienceCampuses: <String>[],
                hasSignPoints: false,
              ),
            ],
            totalElements: 1,
            totalPages: 1,
            size: 20,
            number: 1,
          ),
        );
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: ShellFixture(
            user: const UserSummary(username: 'student'),
            store: store,
            writeEnabled: enabled,
            snapshots: resolvedHomeSnapshots(),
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
      expect(
        find.widgetWithText(FilledButton, '选课'),
        enabled ? findsOneWidget : findsNothing,
      );
    });
  }
}
