import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_test_support/navigation.dart' show openFeature;
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('直接选课只调用一次提交，并发连点受阻且回读失败不丢失状态', (tester) async {
    final writeGate = Completer<ActionResult>();
    final readbackGate = Completer<Object?>();
    final client = FakeBridgeSessionClient()..savedSession = true;
    client
      ..onFetchCoreSlot = (id, _, _) async {
        if (id == CoreSlotId.spocCourses) return const <SpocCourse>[];
        if (id == CoreSlotId.importedSchedule) return const <CourseHubWeek>[];
        if (id == CoreSlotId.scheduleTerms) return const FeatureResult.empty();
        if (id == CoreSlotId.ygdk ||
            id == CoreSlotId.signinToday ||
            id == CoreSlotId.cgyyOrders ||
            id == CoreSlotId.exams ||
            id == CoreSlotId.spocAssignments ||
            id == CoreSlotId.judgeSummaries) {
          return client.defaultCoreValue(id);
        }
        if (id != CoreSlotId.bykcChosen) {
          return const {
                CoreSlotId.scheduleToday,
                CoreSlotId.scheduleWeeks,
              }.contains(id)
              ? const FeatureResult.empty()
              : null;
        }
        if (!writeGate.isCompleted) {
          return const ReadResult<List<BykcChosenCourse>>(
            resolvedRoute: ConnectionMode.direct,
            data: <BykcChosenCourse>[],
          );
        }
        return readbackGate.future;
      }
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is! BykcCoursesKey) return client.defaultDynamicValue(key);
        if (!writeGate.isCompleted) {
          return const ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: PageInfo(page: 1, size: 8, total: 1, totalPages: 1),
            data: BykcCourseCatalogPage(
              complete: true,
              content: <BykcCourseCatalogItem>[
                BykcCourseCatalogItem(
                  course: BykcCourse(
                    id: 42,
                    courseName: '合成博雅',
                    status: BykcCourseStatus.available,
                    selectEligibility: ActionEligibility.allowed,
                    deselectEligibility: ActionEligibility.denied,
                  ),
                  audienceCampuses: <String>[],
                  hasSignPoints: false,
                ),
              ],
              totalElements: 1,
              totalPages: 1,
              size: 8,
              number: 1,
            ),
          );
        }
        return readbackGate.future;
      }
      ..onWrite = (_) => writeGate.future;
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    final accounts = await startup.widgetAccounts(tester);
    await tester.pumpWidget(
      buildTestHost(
        backend: adapter,
        localAccountStore: accounts,
        initialDestination: UiDestination.study,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    expect(find.widgetWithText(FilledButton, '选课'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, '选课'));
    await tester.pump();
    expect(client.writeOperations, <WriteOperation>[
      WriteOperation.bykcSelectCourse,
    ]);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '选课中…'))
          .onPressed,
      isNull,
    );

    writeGate.complete(
      const ActionResult(
        operation: WriteOperation.bykcSelectCourse,
        success: true,
        message: '已选课',
      ),
    );
    await tester.pump();
    readbackGate.completeError(
      const BackendException(UbaaErrorCode.networkError),
    );
    await tester.pumpAndSettle();
    expect(client.writeOperations, <WriteOperation>[
      WriteOperation.bykcSelectCourse,
    ]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
