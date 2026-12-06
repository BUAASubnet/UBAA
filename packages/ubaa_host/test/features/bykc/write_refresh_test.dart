import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/src/common/read_navigator.dart';

import '../../support/host_harness.dart';

void main() {
  for (final failRefresh in [false, true]) {
    testWidgets('选课成功后刷新列表，网络失败=$failRefresh', (tester) async {
      tester.view.physicalSize = const Size(1100, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final accounts = await support.widgetAccounts(tester);
      var postWriteReads = 0;
      late final FakeBridgeSessionClient client;
      client = FakeBridgeSessionClient()
        ..savedSession = true
        ..onFetchDynamicSlot = (key, _, _) async {
          if (key is! BykcCoursesKey) {
            return const FeatureResult.empty(
              resolvedRoute: ConnectionMode.direct,
            );
          }
          final committed = client.writeOperations.isNotEmpty;
          if (committed) {
            postWriteReads++;
            if (failRefresh) {
              throw const BackendException(UbaaErrorCode.networkError);
            }
          }
          return FeatureResult.success(
            resolvedRoute: ConnectionMode.direct,
            pagination: FeaturePagination(page: key.page, size: 20, total: 1),
            details: [
              FeatureDetail(
                title: '合成课程',
                presentation: BykcCoursePresentation(
                  id: 42,
                  courseName: '合成课程',
                  status: committed
                      ? BykcCourseStatus.selected
                      : BykcCourseStatus.available,
                  selected: committed,
                ),
                actions: committed
                    ? const []
                    : const [
                        BykcSelectAction(
                          courseId: 42,
                          eligibility: ActionEligibility.allowed,
                        ),
                      ],
              ),
            ],
          );
        };
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
        ),
      );
      await accounts.settle(tester);
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.bykc);
      await tester.tap(find.widgetWithText(FilledButton, '选课'));
      await accounts.settle(tester);
      await tester.pumpAndSettle();

      expect(client.writeOperations, [WriteOperation.bykcSelectCourse]);
      expect(postWriteReads, greaterThan(0));
      final page = tester.state<FeatureReadNavigatorState>(
        find.byType(FeatureReadNavigator),
      );
      final snapshot = page.currentFrame.snapshot;
      if (failRefresh) {
        expect(snapshot.error?.code, UbaaErrorCode.networkError);
      } else {
        expect(find.text('选课成功'), findsOneWidget);
        expect(snapshot.error, isNull);
        expect(
          (snapshot.details.single.presentation! as BykcCoursePresentation)
              .selected,
          isTrue,
        );
      }
      await tester.pump(const Duration(seconds: 3));
      expect(client.writeOperations, [WriteOperation.bykcSelectCourse]);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
