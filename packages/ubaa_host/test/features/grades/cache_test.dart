import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as startup;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('宿主加载成绩后遇到刷新失败，仍保留已有本地缓存内容', (tester) async {
    final accounts = await startup.widgetAccounts(tester);
    var failNext = false;
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..onFetchCoreSlot = (id, _, _) async {
        if (id != CoreSlotId.grades) {
          return const FeatureResult.empty(
            resolvedRoute: ConnectionMode.direct,
          );
        }
        if (failNext) {
          throw const BackendException(UbaaErrorCode.networkError);
        }
        return const FeatureResult.success(
          resolvedRoute: ConnectionMode.direct,
          details: [
            FeatureDetail(
              title: '高等数学',
              presentation: GradePresentation(
                GradeRecord(
                  courseName: '高等数学',
                  courseCode: 'MATH101',
                  score: '95',
                ),
              ),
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

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final first = await shell.details.gradesAccess.loadAllGrades!(true, (_) {});
    expect(first.terms, hasLength(1));
    expect(first.terms.single.result.details.single.title, '高等数学');

    failNext = true;
    await expectLater(
      shell.details.gradesAccess.loadAllGrades!(true, (_) {}),
      throwsA(
        isA<UiError>().having(
          (e) => e.code,
          'code',
          UbaaErrorCode.networkError,
        ),
      ),
    );
    final preserved = shell.reads.snapshotListenables[FeatureId.grades]!.value;
    expect(preserved.details.single.title, '高等数学');
    expect(preserved.error?.code, UbaaErrorCode.networkError);
    await tester.pumpWidget(const SizedBox());
  });
}
