import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'package:ubaa_test_support/ubaa_test_support.dart';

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
            return client.defaultDynamicValue(key);
          }
          final committed = client.writeOperations.isNotEmpty;
          if (committed) {
            postWriteReads++;
            if (failRefresh) {
              throw const BackendException(UbaaErrorCode.networkError);
            }
          }
          return ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: PageInfo(
              page: key.page,
              size: 20,
              total: 1,
              totalPages: 1,
            ),
            data: BykcCourseCatalogPage(
              complete: true,
              content: <BykcCourseCatalogItem>[
                BykcCourseCatalogItem(
                  course: BykcCourse(
                    id: 42,
                    courseName: '合成课程',
                    status: committed
                        ? BykcCourseStatus.selected
                        : BykcCourseStatus.available,
                    selected: committed,
                    selectEligibility: committed
                        ? ActionEligibility.denied
                        : ActionEligibility.allowed,
                    deselectEligibility: committed
                        ? ActionEligibility.allowed
                        : ActionEligibility.denied,
                  ),
                  audienceCampuses: const <String>[],
                  hasSignPoints: false,
                ),
              ],
              totalElements: 1,
              totalPages: 1,
              size: 20,
              number: key.page,
            ),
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
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final slotState = shell.host.store!
          .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
            const BykcCoursesKey(page: 1, size: 20, all: true),
          )
          .value;
      if (failRefresh) {
        expect(slotState.issue?.code, UbaaErrorCode.networkError);
        expect(find.text('选课成功，列表暂未更新'), findsOneWidget);
      } else {
        expect(find.text('选课成功'), findsOneWidget);
        expect(slotState.issue, isNull);
        expect(slotState.data!.data.content.single.course.selected, isTrue);
      }
      await tester.pump(const Duration(seconds: 3));
      expect(client.writeOperations, [WriteOperation.bykcSelectCourse]);
      await tester.pumpWidget(const SizedBox());
    });
  }
}
