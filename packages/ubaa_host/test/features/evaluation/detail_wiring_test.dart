import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/recovery.dart' show widgetAccounts;
import 'package:ubaa_ui/src/features/evaluation/detail_view.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../../support/host/recording_backend.dart';
import '../../support/host_harness.dart';

void main() {
  testWidgets('生产宿主将评教提交能力接到评教专属页', (tester) async {
    final accounts = await widgetAccounts(tester);
    final backend = FixtureRecordingBackend()..signedIn = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: backend.adapter,
        localAccountStore: accounts,
        credentialVault: MemoryCredentialVault(),
        initialDestination: UiDestination.study,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.evaluation);

    final page = tester.widget<EvaluationDetailView>(
      find.byType(EvaluationDetailView),
    );
    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(page.access, same(shell.details.evaluationAccess));
    expect(page.access.submit, isNotNull, reason: 'submit');
    final result = await page.access.submit!([
      const EvaluationSubmitTarget(
        rwid: 'task',
        wjid: 'questionnaire',
        kcdm: 'course',
      ),
    ]);
    expect(result.operation, WriteOperation.evaluationSubmitCourses);
    expect(backend.writeOperations, <WriteOperation>[
      WriteOperation.evaluationSubmitCourses,
    ]);
  });
}
